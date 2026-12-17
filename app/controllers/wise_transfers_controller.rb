# frozen_string_literal: true

class WiseTransfersController < ApplicationController
  include SetEvent
  include Admin::TransferApprovable
  include Admin::ReviewRedirect
  include Admin::PaymentApprovable

  before_action :set_event, only: %i[new create]
  before_action :set_wise_transfer, only: %i[show update approve reject mark_sent mark_failed]

  def show
    authorize! @wise_transfer

    redirect_to @wise_transfer.local_hcb_code
  end

  def new
    @wise_transfer = @event.wise_transfers.build

    authorize! @wise_transfer
    render layout: "transfer"
  end

  def create
    @wise_transfer = @event.wise_transfers.build(wise_transfer_params.except(:file).merge(user: current_user))
    @wise_transfer.recipient_information ||= {}

    authorize! @wise_transfer

    if @wise_transfer.amount_cents > SudoModeHandler::THRESHOLD_CENTS
      return unless enforce_sudo_mode # rubocop:disable Style/SoleNestedConditional
    end

    if @wise_transfer.save
      if wise_transfer_params[:file]
        ::ReceiptService::Create.new(
          uploader: current_user,
          attachments: wise_transfer_params[:file],
          upload_method: :transfer_create_page,
          receiptable: @wise_transfer.reload_ledger_item # the association was cached as nil while the transfer's pending transaction was being created
        ).run!
      end
      redirect_to url_for(@wise_transfer.local_hcb_code), flash: { success: "Your Wise transfer has been sent!" }
    else
      render "new", layout: "transfer", status: :unprocessable_content
    end

  end

  def approve
    authorize! @wise_transfer
    return unless enforce_sudo_mode

    ensure_admin_may_approve!(@wise_transfer, amount_cents: @wise_transfer.quoted_usd_amount_cents)
    ensure_legal_entity_payable!(@wise_transfer, classification: params[:classification])

    @wise_transfer.mark_approved!

    # Approving only assigns the transfer; sending it is the next step on the
    # review page, so go there even when approving from a table's popover.
    redirect_to wise_transfer_process_admin_path(@wise_transfer), flash: { success: "You have assigned yourself to this Wise transfer." }
  rescue => e
    redirect_to wise_transfer_process_admin_path(@wise_transfer), flash: { error: e.message }
  end

  def update
    authorize! @wise_transfer
    @event = @wise_transfer.event

    @wise_transfer.assign_attributes(wise_transfer_params)

    unless @wise_transfer.valid?
      return redirect_to wise_transfer_process_admin_path(@wise_transfer), flash: { error: @wise_transfer.errors.full_messages.to_sentence }
    end

    # Only re-check limits when the amount goes above what has already been
    # approved, so edits that don't send more money don't add approval attempts.
    # This compares against approvals by any admin: an edit that stays within
    # what someone already approved isn't checked against the editor's limit.
    # `approved` doesn't include `redundantly_approved` attempts.
    approved_amount_cents = @wise_transfer.approval_attempts.approved.maximum(:attempted_amount_cents).to_i
    needs_approval = @wise_transfer.usd_amount_cents_changed? && @wise_transfer.usd_amount_cents.present? && @wise_transfer.usd_amount_cents > approved_amount_cents

    # Check and save in one transaction, so a save that fails doesn't leave the
    # approved attempt using up the admin's limit while the amount is unchanged.
    denial_message = nil
    ActiveRecord::Base.transaction do
      ensure_admin_may_approve!(@wise_transfer, amount_cents: @wise_transfer.usd_amount_cents) if needs_approval
      @wise_transfer.save!
    rescue Governance::Admin::Transfer::ApprovalAttempt::DeniedError => e
      # Rescued inside the transaction so the denied attempt is still saved and
      # shows in the approval history. The edit itself isn't saved.
      denial_message = e.message
    end

    if denial_message
      redirect_to wise_transfer_process_admin_path(@wise_transfer), flash: { error: denial_message }
    else
      redirect_to wise_transfer_process_admin_path(@wise_transfer), flash: { success: "Edited the Wise transfer." }
    end
  rescue Governance::Admin::Transfer::Limit::MissingApprovalLimitError, ActiveRecord::RecordInvalid => e
    redirect_to wise_transfer_process_admin_path(@wise_transfer), flash: { error: e.message }
  end

  def mark_sent
    authorize! @wise_transfer

    @wise_transfer.assign_attributes(wise_transfer_params)

    begin
      @wise_transfer.mark_sent!

      flash[:success] = "Marked as sent."
    rescue ActiveRecord::RecordInvalid => e
      # Stay on the review screen so the admin can fix the details.
      return redirect_to wise_transfer_process_admin_path(@wise_transfer), flash: { error: e.record.errors.full_messages.to_sentence }
    end

    redirect_after_review wise_transfer_process_admin_path(@wise_transfer)
  end

  def reject
    authorize! @wise_transfer

    @wise_transfer.mark_rejected!(current_user)

    @wise_transfer.local_hcb_code.comments.create(content: params[:comment], user: current_user, action: :rejected_transfer) if params[:comment]

    redirect_back_or_to wise_transfer_process_admin_path(@wise_transfer), flash: { success: "Wise transfer has been canceled." }
  end

  def mark_failed
    authorize! @wise_transfer

    # Locked so a double submit can't fail the transfer, and email about it, twice.
    @wise_transfer.with_lock do
      raise ArgumentError, "This Wise transfer has already been marked as failed." if @wise_transfer.failed?
      raise ArgumentError, "This Wise transfer is #{@wise_transfer.aasm_state}, so it can't be marked as failed.#{" Reject it instead." if @wise_transfer.may_mark_rejected?}" unless @wise_transfer.may_mark_failed?

      @wise_transfer.mark_failed!(params[:reason], not_debited: params[:not_debited] == "1")
    end

    redirect_back_or_to wise_transfer_process_admin_path(@wise_transfer), flash: { success: "Marked as failed." }
  rescue ArgumentError => e
    redirect_back_or_to wise_transfer_process_admin_path(@wise_transfer), flash: { error: e.message }
  end

  def generate_quote
    authorize! WiseTransfer.new

    money = Money.from_amount(params[:amount].to_f, params[:currency])
    quote = WiseTransfer.generate_quote(money)

    render plain: quote.format, content_type: "text/plain"
  end

  private

  def wise_transfer_params
    keys = [:memo,
            :amount,
            :payment_for,
            :recipient_name,
            :recipient_email,
            :account_number,
            :institution_number,
            :branch_number,
            :recipient_country,
            :currency,
            :address_line1,
            :address_line2,
            :address_city,
            :address_postal_code,
            :address_state,
            :wise_id,
            :wise_recipient_id,
            { file: [] }] + WiseTransfer.recipient_information_accessors

    keys << :usd_amount if current_user.admin?

    params.require(:wise_transfer).permit(keys)
  end

  def set_wise_transfer
    @wise_transfer = WiseTransfer.find(params[:id])
  end

end
