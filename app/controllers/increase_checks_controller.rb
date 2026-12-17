# frozen_string_literal: true

class IncreaseChecksController < ApplicationController
  include SetEvent
  include ResolvesPaymentRecipient
  include Admin::TransferApprovable
  include Admin::ReviewRedirect
  include Admin::PaymentApprovable

  before_action :set_event, only: %i[new create]
  before_action :set_check, only: %i[approve reject stop edit update]

  def new
    @check = @event.increase_checks.build

    authorize! @check

    render layout: "transfer"
  end

  def create
    params[:increase_check][:amount] = Monetize.parse(params[:increase_check][:amount]).cents

    @check = @event.increase_checks.build(check_params.except(:file).merge(user: current_user))

    authorize! @check

    if @check.amount > SudoModeHandler::THRESHOLD_CENTS
      return unless enforce_sudo_mode # rubocop:disable Style/SoleNestedConditional
    end

    if @check.save
      if check_params[:file]
        ::ReceiptService::Create.new(
          uploader: current_user,
          attachments: check_params[:file],
          upload_method: :transfer_create_page,
          receiptable: @check.reload_ledger_item # the association was cached as nil while the transfer's pending transaction was being created
        ).run!
      end
      redirect_to url_for(@check.local_hcb_code), flash: { success: "Your check has been sent!" }
    else
      render "new", layout: "transfer", status: :unprocessable_content
    end
  end

  def edit
    authorize! @check
    @event = @check.event
  end

  def update
    authorize! @check
    @event = @check.event
    params.require(:increase_check)[:amount] = Monetize.parse(params[:increase_check][:amount]).cents
    if @check.update(check_params.except(:file))
      redirect_to increase_check_process_admin_path(@check), flash: { success: "Check has been updated." }
    else
      render :edit, status: :unprocessable_content
    end
  end

  def approve
    authorize! @check
    return unless enforce_sudo_mode

    ensure_admin_may_approve!(@check, amount_cents: @check.amount)
    ensure_legal_entity_payable!(@check, classification: params[:classification])

    @check.send_check!(approved_by: current_user)

    redirect_after_review increase_check_process_admin_path(@check), flash: { success: "Check has been sent!" }

  rescue Faraday::Error => e
    redirect_to increase_check_process_admin_path(@check), flash: { error: "Something went wrong: #{ColumnService.error_to_admin_message(e)}" }
  rescue => e
    redirect_to increase_check_process_admin_path(@check), flash: { error: e }
  end

  def reject
    authorize! @check

    @check.local_hcb_code.comments.create(content: params[:comment], user: current_user, action: :rejected_transfer) if params[:comment]

    @check.mark_rejected!(current_user)

    redirect_back_or_to increase_check_process_admin_path(@check), flash: { success: "Check has been canceled." }
  end

  def stop
    authorize! @check

    @check.stop!

    redirect_back_or_to url_for(@check.local_hcb_code), flash: { success: "Check has been stopped." }
  end

  private

  def check_params
    permitted = params.require(:increase_check).permit(
      :memo,
      :amount,
      :payment_for,
      :recipient_name,
      :recipient_company,
      :address_line1,
      :address_line2,
      :address_city,
      :address_state,
      :recipient_email,
      :send_email_notification,
      :address_zip,
      :payment_recipient_id,
      file: []
    )
    @check_params ||= scope_payment_recipient!(permitted)
  end

  def set_check
    @check = IncreaseCheck.find(params[:id])
  end

end
