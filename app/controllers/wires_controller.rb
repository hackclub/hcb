# frozen_string_literal: true

class WiresController < ApplicationController
  include SetEvent
  include ResolvesPaymentRecipient
  include Admin::TransferApprovable
  include Admin::PaymentApprovable

  skip_before_action :signed_in_user, only: :track

  before_action :set_event, only: %i[new create]
  before_action :set_wire, only: %i[show track reject send_wire edit update]

  def show
    authorize @wire

    redirect_to @wire.local_hcb_code
  end

  # Shared with the recipient, who usually has no HCB account, through a signed link.
  def track
    begin
      authorize @wire
    rescue Pundit::NotAuthorizedError
      raise unless Wire.find_signed(params[:s], purpose: :tracking) == @wire
    end

    reference = @wire.uetr.presence || @wire.column_id
    @tracking = Wire::UETR::Tracking.new(Wire::UETR.lookup(reference)) if reference.present?
  rescue Faraday::Error => e
    Rails.error.report(e)
    @tracking_unavailable = true
  end

  def new
    @wire = @event.wires.build

    authorize @wire

    render layout: "transfer"
  end

  def create
    @wire = @event.wires.build(wire_params.except(:file).merge(user: current_user))

    authorize @wire

    if @wire.amount_cents > SudoModeHandler::THRESHOLD_CENTS
      return unless enforce_sudo_mode # rubocop:disable Style/SoleNestedConditional
    end

    if @wire.save
      if wire_params[:file]
        ::ReceiptService::Create.new(
          uploader: current_user,
          attachments: wire_params[:file],
          upload_method: :transfer_create_page,
          receiptable: @wire.reload_ledger_item # the association was cached as nil while the transfer's pending transaction was being created
        ).run!
      end
      redirect_to url_for(@wire.local_hcb_code), flash: { success: "Your wire has been sent!" }
    else
      render "new", layout: "transfer", status: :unprocessable_content
    end
  end

  def edit
    authorize @wire
    @event = @wire.event
  end

  def update
    authorize @wire
    @event = @wire.event
    if @wire.update(wire_params)
      redirect_to wire_process_admin_path(@wire), flash: { success: "Edited the wire." }
    else
      redirect_to wire_process_admin_path(@wire), flash: { error: @wire.errors.full_messages.to_sentence }
    end
  end


  def send_wire
    authorize @wire

    fee_event = @wire.small_wire_fee_event
    fee_chargeable = @wire.fee_chargeable?
    raise ArgumentError, unchargeable_fee_message(fee_event) if params[:fee_decision] == "charge" && !fee_chargeable
    if fee_chargeable && !params[:fee_decision].in?(%w[charge waive])
      return redirect_to wire_process_admin_path(@wire), flash: { error: "Choose whether to charge #{fee_event.name} the #{helpers.render_money Wire::SMALL_WIRE_FEE_AMOUNT_CENTS} fee for this wire." }
    end

    charge_fee = fee_chargeable && params[:fee_decision] == "charge"

    ensure_admin_may_approve!(@wire, amount_cents: @wire.usd_amount_cents)
    ensure_legal_entity_payable!(@wire, classification: params[:classification])

    @wire.with_lock do
      raise ArgumentError, "This wire has already been processed." unless @wire.may_mark_approved?

      if charge_fee
        charge_small_wire_fee!(fee_event)
      elsif fee_chargeable
        @wire.local_hcb_code.comments.create!(content: "Made an exception: didn't charge the #{helpers.render_money Wire::SMALL_WIRE_FEE_AMOUNT_CENTS} fee for this wire under #{helpers.render_money Wire::MINIMUM_AMOUNT_CENTS}.", user: current_user, admin_only: true)
      end

      @wire.send_wire!(small_wire_fee_charged: charge_fee)
    end

    redirect_to wire_process_admin_path(@wire), flash: { success: "Thanks for approving that wire." }

  rescue Faraday::Error => e
    redirect_to wire_process_admin_path(@wire), flash: { error: "Something went wrong: #{ColumnService.error_to_admin_message(e)}" }
  rescue => e
    redirect_to wire_process_admin_path(@wire), flash: { error: e.message }
  end

  def reject
    authorize @wire

    @wire.mark_rejected!

    @wire.local_hcb_code.comments.create(content: params[:comment], user: current_user, action: :rejected_transfer) if params[:comment]

    redirect_back_or_to wire_process_admin_path(@wire), flash: { success: "Wire has been canceled." }
  end

  private

  def unchargeable_fee_message(fee_event)
    reason = if fee_event.nil?
               "it has no organization to charge the fee to"
             elsif !@wire.below_minimum?
               "it's at least #{helpers.render_money Wire::MINIMUM_AMOUNT_CENTS}, so there's no fee"
             else
               "#{fee_event.name}'s fee is waived"
             end

    "This wire wasn't sent: #{reason}. Reload the page and try again."
  end

  def charge_small_wire_fee!(fee_event)
    wire_link = @wire.reimbursement_payout_holding.present? ? reimbursement_report_url(@wire.reimbursement_payout_holding.report) : ledger_item_url(@wire.ledger_item)
    WireService::ChargeSmallWireFee.new(event: fee_event, link: wire_link, requested_by: current_user).run
  end

  def wire_params
    permitted = params.require(:wire).permit(
      [:memo,
       :amount,
       :payment_for,
       :recipient_name,
       :recipient_email,
       :account_number,
       :bic_code,
       :recipient_country,
       :currency,
       :address_line1,
       :address_line2,
       :address_city,
       :address_postal_code,
       :address_state,
       :payment_recipient_id,
       :send_email_notification,
       { file: [] }] + Wire.recipient_information_accessors
    )
    @wire_params ||= scope_payment_recipient!(permitted)
  end

  def set_wire
    @wire = Wire.find(params[:id])
  end

end
