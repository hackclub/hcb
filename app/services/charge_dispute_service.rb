# frozen_string_literal: true

# Moves money between an organization and Stripe as a payer disputes a
# donation or invoice payment, the way ops used to by hand:
#
# - When Stripe withdraws the disputed amount, top up Stripe with it from the
#   organization (and un-front the payment, in case it hasn't been paid out to
#   the organization yet).
# - If the organization wins, pay the amount back out to the organization.
# - If the organization loses, top up Stripe with the dispute fee from the
#   organization too.
#
# Top-ups and payouts carry the donation or invoice's short code as their
# statement descriptor, so they land on its HCB code and the organization's
# ledger (see EventMappingEngine::Map::HcbCodes::Short), as refunds do.
class ChargeDisputeService
  def initialize(dispute:)
    @dispute = dispute
  end

  def withdraw
    return notify_ops("find the payment it's on, and take the disputed amount from its organization") unless payment

    record_status
    payment.canonical_pending_transactions.each { |cpt| cpt.update(fronted: false) }

    return unless usd?("take the disputed amount from the organization")

    ensure_topup(:withdrawal, amount_cents: @dispute[:amount], description: "Dispute of #{payment_name}")
  end

  def reinstate
    return unless payment

    record_status
    return unless usd?("pay the disputed amount back to the organization")
    # Only pay back what was withdrawn here, not disputes ops handled by hand
    return unless withdrawn?
    return Rails.error.unexpected("Dispute #{@dispute[:id]} had its funds reinstated without a win") unless @dispute[:status] == "won"

    StripeService::Payout.create(
      {
        amount: @dispute[:amount],
        currency: "usd",
        statement_descriptor: payment.short_code_memo,
        metadata: { stripe_dispute_id: @dispute[:id], hcb_code: payment.local_hcb_code.hcb_code }
      },
      { idempotency_key: "charge-dispute-reinstated-#{@dispute[:id]}" }
    )
  end

  def charge_fee_if_lost
    return unless payment

    record_status
    return unless @dispute[:status] == "lost"
    return unless usd?("charge the organization the dispute fee")
    return unless withdrawn?

    fee_cents = Array(@dispute[:balance_transactions]).sum { |balance_transaction| balance_transaction[:fee].to_i }
    return unless fee_cents.positive?

    ensure_topup(:fee, amount_cents: fee_cents, description: "Fee for the lost dispute of #{payment_name}")
  end

  private

  def payment
    return @payment if defined?(@payment)

    @payment = Invoice.find_by(stripe_charge_id: @dispute[:charge]) || Donation.find_by(stripe_payment_intent_id: @dispute[:payment_intent])
    Rails.error.unexpected("Received a charge dispute (#{@dispute[:id]}) on a nonexistent invoice or donation") if @payment.nil?

    @payment
  end

  def payment_name
    "#{payment.class.name.downcase} #{payment.id}"
  end

  def usd?(manual_step)
    return true if @dispute[:currency] == "usd"

    notify_ops(manual_step)
    false
  end

  def record_status
    return if payment.stripe_dispute_status.in?(%w[won lost]) && !@dispute[:status].in?(%w[won lost])

    # Skips validations, so an old payment that no longer passes them can't
    # stop the money from moving
    payment.update_attribute(:stripe_dispute_status, @dispute[:status])
  end

  def notify_ops(manual_step)
    AdminMailer.with(
      dispute_id: @dispute[:id],
      amount_cents: @dispute[:amount],
      currency: @dispute[:currency],
      payment:,
      manual_step:
    ).charge_dispute_needs_attention.deliver_later
  end

  def topup(purpose)
    StripeTopup.where("metadata @> ?", { stripe_dispute_id: @dispute[:id], purpose: }.to_json).first
  end

  # Whether the disputed amount was taken from the organization here. A
  # withdrawal top-up that never reached Stripe is sent again first, so a win
  # never pays out (nor a loss charges a fee on) money that wasn't withdrawn; if
  # it still can't be sent, this raises, and Stripe redelivers the event.
  def withdrawn?
    withdrawal = topup(:withdrawal)
    return false if withdrawal.nil?

    withdrawal.create_on_stripe!
    true
  end

  # Tops up Stripe once per dispute and purpose, however many times (or however
  # concurrently) Stripe delivers the event. The payment's row lock serializes
  # the check and the create, and a top-up whose Stripe call failed last time is
  # retried, rather than taken as done.
  def ensure_topup(purpose, amount_cents:, description:)
    stripe_topup = payment.with_lock do
      topup(purpose) || StripeTopup.create!(
        amount_cents:,
        statement_descriptor: payment.short_code_memo,
        description:,
        metadata: { stripe_dispute_id: @dispute[:id], purpose:, hcb_code: payment.local_hcb_code.hcb_code }
      )
    end

    # A new top-up was sent to Stripe as the lock's transaction committed; this
    # retries one an earlier delivery created but couldn't send
    stripe_topup.create_on_stripe!
  end

end
