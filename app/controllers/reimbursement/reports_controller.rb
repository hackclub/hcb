# frozen_string_literal: true

module Reimbursement
  class ReportsController < ApplicationController
    include SetEvent
    include Admin::TransferApprovable

    before_action :set_report_user_and_event, except: [:create, :quick_expense, :start, :finished, :bulk_upload_form, :bulk_upload, :bulk_upload_template]
    before_action :set_event, only: [:start, :finished, :bulk_upload_form, :bulk_upload, :bulk_upload_template]
    skip_before_action :signed_in_user, only: [:show, :start, :create, :finished]
    skip_verify_authorized only: [:start, :finished]

    invisible_captcha only: [:create], honeypot: :subtitle

    # POST /reimbursement_reports
    def create
      @event = Event.find(report_params[:event_id])
      user = User.create_with(creation_method: :reimbursement_report).find_or_create_by!(email: report_params[:email])
      @report = @event.reimbursement_reports.build(report_params.except(:email, :receipt_id, :value).merge(user:, inviter: allowed_to?(:record_as_inviter?, @event) ? current_user : nil, currency: user.default_payout_method&.currency || "USD"))

      authorize! @report

      if @report.reviewer_selectable? && params[:reimbursement_report][:reviewer_id].present?
        reviewer = User.find_by_public_id!(params[:reimbursement_report][:reviewer_id])
        unless @report.eligible_reviewers.exists?(reviewer.id)
          return redirect_back fallback_location: event_reimbursements_path(@event), flash: { error: "The selected reviewer is not eligible for this report." }
        end

        @report.reviewer = reviewer
      end

      if report_params[:receipt_id]
        receipt = Receipt.find(report_params[:receipt_id])

        authorize! receipt, to: :link?
      end

      if @report.save
        if receipt
          @expense = @report.expenses.create!(value: report_params[:value], memo: report_params[:report_name])
          receipt.update!(receiptable: @expense)
        end
        if current_user && user == current_user
          redirect_to @report
        elsif allowed_to?(:return_to_org_reimbursements?, @event)
          redirect_to event_reimbursements_path(@event), flash: { success: "Report created." }
        else
          # User not signed in (creating via public page)
          redirect_to finished_reimbursement_reports_path(@event)
        end
      else
        redirect_back fallback_location: event_reimbursements_path(@event), flash: { error: @report.errors.full_messages.to_sentence }
      end
    end

    def bulk_upload_form
      authorize! @event.reimbursement_reports.build, to: :bulk_create?
    end

    def bulk_upload
      authorize! @event.reimbursement_reports.build, to: :bulk_create?

      unless params[:csv_file].present?
        flash.now[:error] = "Please select a CSV file to upload"
        render :bulk_upload_form, status: :unprocessable_content
        return
      end

      result = Reimbursement::ReportService::BulkCreate.new(
        event: @event,
        csv_file: params[:csv_file],
        sent_by: current_user,
        reviewer_id: params[:reviewer_id]
      ).run

      if result.success?
        redirect_to event_reimbursements_path(@event), flash: { success: "Successfully created #{result.reports.count} reimbursement #{"report".pluralize(result.reports.count)}!" }
      else
        flash.now[:error] = result.errors.join(". ")
        render :bulk_upload_form, status: :unprocessable_content
      end
    end

    def bulk_upload_template
      authorize! @event.reimbursement_reports.build, to: :bulk_create?

      csv_content = CSV.generate do |csv|
        csv << Reimbursement::ReportService::BulkCreate::ALL_HEADERS
        csv << ["contributor@example.com", "Conference expenses", "50000", "Thanks for your help!"]
      end

      send_data csv_content,
                filename: "reimbursement_reports_template.csv",
                type: "text/csv",
                disposition: "attachment"
    end

    def quick_expense
      @event = Event.find(report_params[:event_id])
      @report = @event.reimbursement_reports.build({ user: current_user, inviter: current_user })

      authorize! @report, to: :create?

      if @report.save
        files = Array(params[:reimbursement_report][:file]).compact_blank

        # One expense per uploaded file, or a single blank expense when there are none.
        expenses = Array.new([files.size, 1].max) { @report.expenses.create!(amount_cents: 0) }
        expenses.zip(files).each do |expense, file|
          expense.attach_quick_expense_receipt!(file, uploader: current_user) if file
        end

        # Open a lone expense for editing; with several, land on the report to review them.
        if expenses.one?
          redirect_to reimbursement_report_path(@report, edit: expenses.first.id)
        else
          redirect_to reimbursement_report_path(@report)
        end
      else
        redirect_to event_reimbursements_path(@event), flash: { error: @report.errors.full_messages.to_sentence }
      end

    end

    def show
      if !signed_in?
        skip_verify_authorized!
        url_queries = { return_to: reimbursement_report_path(@report) }
        url_queries[:email] = params[:email] if params[:email]
        return redirect_to auth_users_path(url_queries), flash: { info: "To continue, please sign in with the email which received the invite." }
      end
      authorize! @report
      @commentable = @report
      @comments = @commentable.comments
      @use_user_nav = @event.nil? || current_user == @user && !@event.users.include?(@user) && !allowed_to?(:view_org_nav_on_own_reports?, @event)
      @editing = params[:edit].to_i

    end

    def wise_transfer_quote
      authorize! @report

      @with_fees_quote_amount = @report.wise_transfer_quote_amount
      @without_fees_quote_amount = @report.wise_transfer_quote_without_fees_amount
      @fees_amount = @with_fees_quote_amount - @without_fees_quote_amount

      render :wise_transfer_quote, layout: false
    end

    def wise_transfer_breakdown
      authorize! @report

      if @report.payout_holding.present?
        @with_fees_quote_amount = Money.from_cents(@report.payout_holding.amount_cents)
        @fees_amount = Money.from_cents(@report.fees_charged_cents)
        @without_fees_quote_amount = @with_fees_quote_amount - @fees_amount
      else
        @with_fees_quote_amount = @report.wise_transfer_quote_amount
        @without_fees_quote_amount = @report.wise_transfer_quote_without_fees_amount
        @fees_amount = @with_fees_quote_amount - @without_fees_quote_amount
      end

      render :wise_transfer_breakdown, layout: false
    end

    # The "Add payout information" modal's contents, fetched when it opens:
    # every payout method's edit form is far too much to put in each report page.
    def payout_methods
      authorize! @report

      render :payout_methods, layout: false
    end

    def start
      unless @event.public_reimbursement_page_available?
        return not_found
      end
    end

    def update_currency
      authorize! @report

      new_currency = @report.payout_method.currency

      begin
        @report.convert_report_currency!(new_currency)

        flash[:success] = "Report updated to #{new_currency}."
      rescue ActiveRecord::RecordInvalid => e
        flash[:error] = e.message
      end

      # Without this the response was an empty 204: the report changed, but the
      # page kept showing the old currency and its "Switch to" button.
      redirect_to @report
    end

    def update_payout_method
      authorize! @report

      begin
        new_method = @report.user.personal_legal_entity.payout_methods.unarchived.find(params[:legal_entity_payout_method_id])

        ActiveRecord::Base.transaction do
          @report.update!(legal_entity_payout_method: new_method)
          @report.convert_report_currency!(new_method.currency) if @report.mismatched_currency?
        end

        flash[:success] = "Payout method saved."
      rescue ActiveRecord::RecordNotFound
        flash[:error] = "Payout method not found."
      rescue ActiveRecord::RecordInvalid => e
        flash[:error] = e.message
      end

      redirect_to @report
    end

    def convert_to_wise_transfer
      authorize! @report

      if @report.payout_method_incomplete?
        flash[:error] = @report.incomplete_payout_method_message
        return redirect_to @report
      end

      wise_transfer = @report.convert_to_wise_transfer!(as: current_user)

      flash[:success] = "Report converted to Wise transfer."
      redirect_to wise_transfer_process_admin_path(wise_transfer)
    end

    def finished
    end

    def edit
      authorize! @report
    end

    def update
      authorize! @report

      @report.assign_attributes(update_reimbursement_report_params)

      authorize! @report, to: :change_event? if @report.event_id_changed?

      if @report.save
        flash[:success] = "Report updated."
        if @report.event_id_previously_changed?
          PaperTrail.request(whodunnit: nil) do
            @report.expenses.update(aasm_state: :pending)
          end
        end
        redirect_to @report
      else
        flash.now[:error] = @report.errors.full_messages.to_sentence
        render :edit, status: :unprocessable_content
      end
    end

    # The following routes handle state changes for the reports.

    def draft

      authorize! @report

      begin
        @report.mark_draft!
        flash[:success] = "Report marked as a draft."
      rescue => e
        flash[:error] = e.message
      end

      redirect_to @report
    end

    def submit
      authorize! @report

      if @report.reviewer_selectable? && !allowed_to?(:skip_choosing_reviewer?, @report) && !@report.reviewer.present? && (@report.assigned_reviewer_required? || params[:reviewer_id].present?)
        reviewer = User.find_by_public_id!(params[:reviewer_id])
        unless @report.eligible_reviewers.exists?(reviewer.id)
          flash[:error] = "The selected reviewer is not eligible for this report."
          redirect_to @report and return
        end
        @report.reviewer = reviewer
      end

      begin
        @report.mark_submitted!

        comment_params = params[:comment]&.permit(:content)

        unless comment_params.nil? || comment_params[:content].blank? && comment_params[:file].blank?
          @comment = @report.comments.build(comment_params.merge(user: current_user))
          unless @comment.save
            flash[:error] = @report.errors.full_messages.to_sentence
            redirect_to @report and return
          end
        end

        flash[:success] = {
          text: "Your report has been submitted for review and your payout method can no longer be changed for this report. When it's approved, you'll be reimbursed via #{@report.payout_method.display_name}.",
        }
      rescue => e
        flash[:error] = e.message
      end

      redirect_to @report
    end

    def request_reimbursement

      authorize! @report

      begin
        @report.mark_reimbursement_requested!
        flash[:success] = "Reimbursement requested; the HCB team will review the request promptly."
      rescue => e
        flash[:error] = e.message
      end

      redirect_to @report
    end

    def admin_approve
      authorize! @report
      return unless enforce_sudo_mode

      if @report.payout_method_incomplete?
        flash[:error] = @report.incomplete_payout_method_message
        return redirect_to @report
      end

      unless @report.may_mark_reimbursement_approved?
        flash[:error] = "This report can't be approved. It must be waiting for HCB's review and have approved expenses that are within its maximum. Its organization must have enough money and not be frozen."
        return redirect_to @report
      end

      # These set the conversion rate and add a fee, so on a USD report they'd change how much is paid out.
      if @report.currency == "USD" && (params[:wise_total_without_fees] || params[:wise_total_including_fees])
        flash[:error] = "This report is in USD, so it can't be approved with Wise totals."
        return redirect_to @report
      end

      if params[:wise_total_without_fees] && params[:wise_total_including_fees]
        wise_total_including_fees_cents = (params[:wise_total_including_fees].to_d * 100).round
        wise_total_without_fees_cents = (params[:wise_total_without_fees].to_d * 100).round

        unless wise_total_including_fees_cents >= wise_total_without_fees_cents
          flash[:error] = "The total including fees must be greater than or equal to the total without fees."
          return redirect_to @report
        end

        unless wise_total_including_fees_cents <= 50_000_00
          flash[:error] = "The total including fees must be less than $50,000."
          return redirect_to @report
        end

        unless ::Shared::AmpleBalance.ample_balance?(wise_total_including_fees_cents, @report.event)
          flash[:error] = "This organization does not have sufficient funds to cover the transfer."
          return redirect_to @report
        end

        if @report.maximum_amount_cents.present? && wise_total_including_fees_cents > @report.maximum_amount_cents
          flash[:error] = "This amount is above the maximum amount set by the organizers."
          return redirect_to @report
        end
      end

      # An approval counts against the admin's transfer limit even if the report isn't approved afterwards, so this
      # comes after the checks above.
      #
      # For Wise, the amount stored on the report is not in USD. By using the passed in :wise_total_including_fees parameter,
      # we're able to track admin transfer amounts based on the amounts used in the reimbursement processing flow.
      wise_amount_cents = (params[:wise_total_including_fees].to_d * 100).round if params[:wise_total_including_fees].present?
      ensure_admin_may_approve!(@report, amount_cents: wise_amount_cents || @report.amount_to_reimburse_cents)

      begin
        @report.with_lock do
          if wise_total_including_fees_cents
            conversion_rate = (wise_total_without_fees_cents.to_d / @report.amount_to_reimburse_cents).round(10)
            @report.update(conversion_rate:)
            approved_amount_usd_cents = @report.expenses.approved.sum { |expense| (expense.amount_cents * expense.conversion_rate).floor }
            fee_expense_value = (wise_total_including_fees_cents - approved_amount_usd_cents).to_d / 100

            @report.expenses.create!(
              value: fee_expense_value,
              memo: "Wise transfer fee",
              type: Reimbursement::Expense::Fee,
              aasm_state: :approved,
              approved_by: current_user,
              approved_at: Time.now
            )
          end
          @report.mark_reimbursement_approved!(approved_by: current_user)
        end
        flash[:success] = "Reimbursement has been approved; the team & report creator will be notified."
      rescue => e
        flash[:error] = e.message
      end

      # Reimbursement::NightlyJob.perform_later

      redirect_to @report
    end

    def admin_send_wise_transfer
      authorize! @report

      if @report.payout_method_incomplete?
        flash[:error] = @report.incomplete_payout_method_message
        return redirect_to @report
      end

      clearinghouse = Event.find_by(id: EventMappingEngine::EventIds::REIMBURSEMENT_CLEARING)
      payout_holding = @report.payout_holding
      payout_holding.with_lock do
        unless payout_holding.settled?
          payout_holding.expense_payouts.pending.each do |expense_payout|
            Reimbursement::ExpensePayoutService::ProcessSingle.new(expense_payout_id: expense_payout.id).run
          end
          Reimbursement::PayoutHoldingService::ProcessSingle.new(payout_holding_id: payout_holding.id).run
          payout_holding.reload
          payout_holding.mark_settled!
        end
        wise_payout_method = @report.payout_method&.details
        wise_payout_method.update(wise_recipient_id: params[:wise_recipient_id])
        wise_transfer = clearinghouse.wise_transfers.create!(
          payment_for: "Reimbursement for #{@report.name}.",
          address_line1: wise_payout_method.address_line1,
          address_line2: wise_payout_method.address_line2,
          address_city: wise_payout_method.address_city,
          address_state: wise_payout_method.address_state,
          address_postal_code: wise_payout_method.address_postal_code,
          recipient_country: wise_payout_method.recipient_country,
          recipient_email: @report.user.email,
          recipient_name: @report.user.full_name,
          bank_name: wise_payout_method.bank_name,
          recipient_information: wise_payout_method.recipient_information,
          currency: @report.currency,
          user: User.system_user,
          usd_amount_cents: payout_holding.amount_cents,
          quoted_usd_amount_cents: payout_holding.amount_cents,
          amount_cents: @report.amount_to_reimburse_cents,
          wise_id: params[:wise_id],
          wise_recipient_id: params[:wise_recipient_id],
          sent_at: Time.now,
          recipient_phone_number: @report.user.phone_number,
          allow_unsupported_recipient: true, # already approved and sent, so let it through
        )
        wise_transfer.mark_approved!
        wise_transfer.mark_sent!
        payout_holding.wise_transfer = wise_transfer
        payout_holding.save!
        payout_holding.mark_sent!
      end

      redirect_to @report
    rescue ActiveRecord::RecordInvalid => e
      flash[:error] = e.message
      redirect_to @report
    end

    def approve
      authorize! @report

      begin
        @report.expenses.pending.includes(:tasks).find_each do |expense|
          expense.mark_approved!(current_user)
        end
        @report.mark_reimbursement_requested!
        flash[:success] = "All expenses have been approved and the reimbursement has been requested; the HCB team will review the request promptly."
      rescue AASM::InvalidTransition
        flash[:error] = @report.reload.reimbursement_requested? ? "This report was already sent for reimbursement." : "This report could not be sent for reimbursement."
      rescue => e
        flash[:error] = e.message
      end

      redirect_to @report
    end

    def reject

      authorize! @report

      begin
        @report.mark_rejected!(rejected_by: current_user)
        flash[:success] = "Rejected & closed the report; no further changes can be made."
      rescue => e
        flash[:error] = e.message
      end

      redirect_to @report
    end

    def retry
      authorize! @report
      return unless enforce_sudo_mode

      payout_holding = @report.payout_holding
      if payout_holding.nil?
        flash[:error] = "Retry is only available for failed payouts."
        return redirect_to @report
      end

      # The holding's state is checked under its lock: a double-click, a
      # reversal, or the user resaving their payout settings (which also
      # settles failed holdings) can transition it between the check and
      # `mark_settled!`, and a stale check would raise AASM::InvalidTransition.
      error = payout_holding.with_lock do
        message = payout_retry_error(payout_holding)
        payout_holding.mark_settled! if message.nil?
        message
      end

      if error
        flash[:error] = error
      else
        flash[:success] = "Retried the payout; it will be sent again on the next nightly payout run."
      end

      redirect_to @report
    end

    def reverse

      authorize! @report

      if @report.payout_holding.nil?
        flash[:error] = "This report can't be reversed yet."
      else
        begin
          @report.payout_holding.reverse!(reversed_by: current_user)
          flash[:success] = "Reversed the report."
        rescue => e
          flash[:error] = e.message
        end
      end

      redirect_to @report
    end

    # this is a custom method for creating a comment
    # that also makes the report as a draft.
    # - @sampoder

    def request_changes

      authorize! @report

      comment_params = params.require(:comment).permit(:content)

      if comment_params[:content].blank? && comment_params[:file].blank?
        flash[:success] = "We've sent this report back to #{@report.user.name} and marked it as a draft."
      else
        @comment = @report.comments.build(comment_params.merge(user: current_user, action: :changes_requested))

        if @comment.save
          flash[:success] = "We've notified #{@report.user.name} of your requested changes."
        else
          flash[:error] = @report.errors.full_messages.to_sentence
          redirect_to @report and return
        end
      end

      begin
        @report.mark_draft!
      rescue => e
        flash[:error] = e.message
        redirect_to @report and return
      end

      redirect_to @report
    end

    def destroy

      authorize! @report

      @report.destroy

      if @event && allowed_to?(:return_to_org_reimbursements?, @event)
        redirect_to event_reimbursements_path(@event)
      else
        redirect_to my_reimbursements_path
      end
    end

    private

    # Returns why the payout can't be retried, or nil when it can. The
    # non-Wise reasons mirror Reimbursement::Report#retryable?; the Wise
    # exclusion is deliberately kept out of `retryable?` (see the note there).
    def payout_retry_error(payout_holding)
      payout_method = @report.payout_method

      return "Retry is only available for failed payouts." unless payout_holding.failed?
      return "Retry is unavailable because there is no payout method on file." if payout_method.blank?
      return "Retry is unavailable because the payout method is unsupported; the payout information must be updated." if payout_method.unsupported?
      return "Retry is unavailable because the payout method was removed; the payout information must be updated." if payout_method.archived?
      return "Wise payouts can't be retried from here yet; use the \"Process transfer\" form to send the Wise transfer instead." if payout_method.details.is_a?(LegalEntity::PayoutMethod::WiseTransfer)

      nil
    end

    def set_report_user_and_event
      @report = Reimbursement::Report.find(params[:report_id] || params[:id])
      @event = @report.event
      @user = @report.user
    rescue ActiveRecord::RecordNotFound
      return redirect_to root_path, flash: { error: "We couldn’t find that report; it may have been deleted." }
    end

    def report_params
      params.require(:reimbursement_report).permit(:report_name, :maximum_amount, :event_id, :email, :invite_message, :receipt_id, :value).compact_blank
    end

    def update_reimbursement_report_params
      reimbursement_report_params = params.require(:reimbursement_report).permit(:report_name, :event_id, :maximum_amount, :reviewer_id).compact
      reimbursement_report_params.delete(:maximum_amount) unless allowed_to?(:set_maximum_amount?, @report)
      reimbursement_report_params.delete(:reviewer_id) unless allowed_to?(:set_reviewer?, @report) || allowed_to?(:set_own_reviewer?, @report)
      reimbursement_report_params
    end

  end
end
