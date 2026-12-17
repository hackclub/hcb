# frozen_string_literal: true

module Reimbursement
  class ExpensesController < ApplicationController
    include ComboboxSearchable

    before_action :set_expense, except: [:create, :move_event_search]

    def create
      @report = Reimbursement::Report.find(params[:report_id])

      mileage = params[:type] == "mileage"
      type = mileage ? "Reimbursement::Expense::Mileage" : "Reimbursement::Expense"
      files = Array(params[:file]).compact_blank

      # One expense per uploaded file, or a single blank expense when there are none.
      @expenses = Array.new([files.size, 1].max) do
        @report.expenses.build(amount_cents: 0, type:, transaction_category_slug: ("travel" if mileage)).tap { |expense| authorize! expense }
      end

      @expenses.zip(files).each do |expense, file|
        return redirect_to @report, flash: { error: expense.errors.full_messages.to_sentence } unless expense.save

        expense.attach_quick_expense_receipt!(file, uploader: current_user) if file
      end
      @expense = @expenses.last

      respond_to do |format|
        format.turbo_stream { render turbo_stream: on_create_streams }
        format.html { redirect_to url_for(@report) }
      end
    end

    def edit
      authorize! @expense
    end

    # Backs the "Create a new report" organization picker on each expense's
    # "Move expense" form: the organizations the user can start a report in.
    def move_event_search
      skip_verify_authorized! # only lists the user's own organizations

      q = params[:q].to_s.strip.presence
      events = current_user.events.not_hidden.filter_demo_mode(false).reorder(:name, :id)
      if q
        pattern = "%#{Event.sanitize_sql_like(q)}%"
        events = events.where("events.name ILIKE :pattern OR events.slug ILIKE :pattern", pattern:)
      end

      options = combobox_page(events.select(:id, :name, :slug)).map do |event|
        { value: event.id, label: helpers.combobox_display(event), badge: helpers.combobox_badge(event) }
      end

      render json: options
    end

    def update
      authorize! @expense

      original_report = @expense.report
      attributes = expense_params

      if params.dig(:reimbursement_expense, :report_reference).present?
        authorize! @expense, to: :admin_move?

        report = find_report_by_reference(params[:reimbursement_expense][:report_reference])
        return redirect_to @expense.report, flash: { error: "We couldn't find that reimbursement report." } if report.nil?
        return redirect_to @expense.report, flash: { error: "Expenses can only be moved into draft reports." } if report.locked?

        attributes = attributes.merge(reimbursement_report_id: report.id)
      end

      if attributes[:reimbursement_report_id] && @expense.reimbursement_report_id != attributes[:reimbursement_report_id].to_i
        @expense.assign_attributes(expense_number: nil, aasm_state: :pending, approved_by_id: nil)
      end
      @expense.assign_attributes(attributes.except(:event_id))

      authorize! @expense # we authorize twice in case the reimbursement_report_id changes

      # Managers can act on every report in their event, but an expense should
      # stay with the person who incurred it. Only admins may reassign it.
      if @expense.report.user_id != original_report.user_id && !admin_signed_in?
        return redirect_to original_report, flash: { error: "Expenses can only be moved to another report belonging to the same person." }
      end

      if attributes[:event_id].presence
        event = Event.find(attributes[:event_id])
        report = event.reimbursement_reports.build({ user: @expense.report.user })
        authorize! report, to: :change_event?
        ActiveRecord::Base.transaction do
          report.save!
          @expense.update!(reimbursement_report_id: report.id, expense_number: nil, aasm_state: :pending, approved_by_id: nil)
        end
      end

      if @expense.save
        respond_to do |format|
          format.turbo_stream { render turbo_stream: on_update_streams }
          format.html { redirect_to @expense.report, flash: { success: "Expense successfully updated." } }
        end
      else
        redirect_to @expense.report, flash: { error: @expense.errors.full_messages.to_sentence }
      end
    end

    def approve
      authorize! @expense

      @expense.mark_approved!(current_user) if @expense.may_mark_approved?

      respond_to do |format|
        format.turbo_stream { render turbo_stream: on_update_streams + approval_prompt_streams }
        format.html { redirect_to @expense.report }
      end
    end

    def unapprove
      authorize! @expense

      @expense.mark_pending!(current_user) if @expense.may_mark_pending?

      respond_to do |format|
        format.turbo_stream { render turbo_stream: on_update_streams }
        format.html { redirect_to @expense.report }
      end
    end

    def destroy
      authorize! @expense

      if @expense.delete
        respond_to do |format|
          format.turbo_stream { render turbo_stream: on_delete_streams }
          format.html { redirect_to @expense.report, flash: { success: "Expense successfully deleted." } }
        end
      else
        redirect_to @expense.report, flash: { error: @expense.errors.full_messages.to_sentence }
      end
    end

    private

    def expense_params
      params.require(:reimbursement_expense).permit(:value, :memo, :description, :reimbursement_report_id, :event_id, :type, :transaction_category_slug).compact_blank
    end

    def set_expense
      @expense = Reimbursement::Expense.find(params[:expense_id] || params[:id])
    end

    # Accepts a report URL (e.g. https://hcb.hackclub.com/reimbursement/reports/QkS9gz),
    # its hashid, its public ID (rmr_…), or its numeric ID.
    def find_report_by_reference(reference)
      reference = reference.to_s.strip
      reference = reference[/\/reimbursement\/reports\/([^\/?#]+)/, 1] || reference

      if reference.match?(/\A\d+\z/)
        Reimbursement::Report.find_by(id: reference)
      else
        Reimbursement::Report.find_by_public_id(reference) || Reimbursement::Report.find_by_hashid(reference)
      end
    end

    def total_turbo_stream
      turbo_stream.replace(:total, partial: "reimbursement/reports/total", locals: { report: @expense.report })
    end

    def blankslate_turbo_stream
      turbo_stream.replace(:blankslate, partial: "reimbursement/reports/blankslate", locals: { report: Reimbursement::Report.find(@expense.reimbursement_report_id) })
    end

    def actions_turbo_stream
      turbo_stream.replace("action-wrapper", partial: "reimbursement/reports/actions", locals: { report: @expense.report, user: @expense.report.user })
    end

    EXPENSE_TYPE_MAP = [Reimbursement::Expense, Reimbursement::Expense::Mileage, Reimbursement::Expense::Fee].index_by(&:to_s).freeze

    def replace_expense_turbo_stream
      turbo_stream.replace(@expense, partial: "reimbursement/expenses/expense", locals: {
                             expense: @expense.becomes(EXPENSE_TYPE_MAP[@expense.type] || Reimbursement::Expense)
                           })
    end

    def new_expense_turbo_streams
      @expenses.map do |expense|
        turbo_stream.append(:expenses, partial: "reimbursement/expenses/expense", locals: { expense:, new: true })
      end
    end

    def on_create_streams
      [actions_turbo_stream, *new_expense_turbo_streams, blankslate_turbo_stream]
    end

    def on_update_streams
      [total_turbo_stream, actions_turbo_stream, replace_expense_turbo_stream]
    end

    def approval_prompt_streams
      report = @expense.report
      return [] unless report.submitted?
      return [] unless report.expenses.pending.none?
      return [] unless report.may_mark_reimbursement_requested?
      return [] unless allowed_to?(:request_reimbursement?, report)
      return [] if report.currency != "USD" && report.wise_transfer_may_exceed_balance?

      [turbo_stream.open_modal("all_expenses_approved_modal")]
    end

    def on_delete_streams
      [total_turbo_stream, actions_turbo_stream, turbo_stream.remove(@expense), blankslate_turbo_stream]
    end

  end
end
