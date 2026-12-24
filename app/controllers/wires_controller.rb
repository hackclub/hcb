# frozen_string_literal: true

class WiresController < ApplicationController
  include SetEvent
  include ResolvesPaymentRecipient
  include Admin::TransferApprovable
  include Admin::ReviewRedirect
  include Admin::PaymentApprovable

  skip_before_action :signed_in_user, only: :track

  before_action :set_event, only: %i[new create]
  before_action :set_wire, only: %i[show track reject send_wire edit update]

  def show
    authorize! @wire

    redirect_to @wire.local_hcb_code
  end

  # Shared with the recipient, who usually has no HCB account, through a signed link.
  def track
    begin
      authorize! @wire
    rescue Authz::NotAuthorized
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

    authorize! @wire

    render layout: "transfer"
  end

  def create
    @wire = @event.wires.build(wire_params.except(:file).merge(user: current_user))

    authorize! @wire

    # The threshold is in USD. If we can't get an exchange rate, require sudo mode.
    above_sudo_threshold = Rails.error.handle(fallback: -> { true }) { @wire.usd_amount_cents > SudoModeHandler::THRESHOLD_CENTS }

    if above_sudo_threshold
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
    authorize! @wire
    @event = @wire.event
  end

  def update
    authorize! @wire
    @event = @wire.event
    if @wire.update(wire_params)
      redirect_to wire_process_admin_path(@wire), flash: { success: "Edited the wire." }
    else
      redirect_to wire_process_admin_path(@wire), flash: { error: @wire.errors.full_messages.to_sentence }
    end
  end


  def send_wire
    authorize! @wire

    ensure_admin_may_approve!(@wire, amount_cents: @wire.usd_amount_cents)
    ensure_legal_entity_payable!(@wire, classification: params[:classification])

    @wire.send_wire!

    if params[:charge_fee] == "1"
      disbursement = DisbursementService::Create.new(
        name: "Low-value wire transfer fee",
        destination_event_id: EventMappingEngine::EventIds::HACK_CLUB_BANK,
        source_event_id: @wire.event.id,
        amount: Wire::SMALL_WIRE_FEE_AMOUNT_CENTS / 100.0,
        requested_by_id: current_user.id,
        fronted: @wire.event.plan.front_disbursements_enabled?,
        transfer_type: "transfer"
      ).run

      disbursement.comments.create!(content: "This #{helpers.render_money(Wire::SMALL_WIRE_FEE_AMOUNT_CENTS)} fee covers the cost of sending a wire under $500: #{ledger_item_url(@wire.ledger_item)}", user: current_user)
    end

    redirect_after_review wire_process_admin_path(@wire), flash: { success: "Thanks for approving that wire." }

  rescue Faraday::Error => e
    redirect_to wire_process_admin_path(@wire), flash: { error: "Something went wrong: #{ColumnService.error_to_admin_message(e)}" }
  rescue => e
    redirect_to wire_process_admin_path(@wire), flash: { error: e.message }
  end

  def reject
    authorize! @wire

    unless @wire.may_mark_rejected?
      return redirect_back_or_to wire_process_admin_path(@wire), flash: { error: "This wire can't be rejected because it's already #{@wire.aasm_state}." }
    end

    @wire.mark_rejected!

    @wire.ledger_item.comments.create(content: params[:comment], user: current_user, action: :rejected_transfer) if params[:comment]

    redirect_back_or_to wire_process_admin_path(@wire), flash: { success: "Wire has been canceled." }
  end

  private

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
       :transaction_category_slug,
       { file: [] }] + Wire.recipient_information_accessors
    )
    @wire_params ||= scope_payment_recipient!(permitted)
  end

  def set_wire
    @wire = Wire.find(params[:id])
  end

end
