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
    return if topup(:withdrawal)

    create_topup(:withdrawal, amount_cents: @dispute[:amount], description: "Dispute of #{payment_name}")
  end

  def reinstate
    return unless payment

    record_status
    return unless usd?("pay the disputed amount back to the organization")
    # Only pay back what was withdrawn here, not disputes ops handled by hand
    return unless topup(:withdrawal)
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
    return unless topup(:withdrawal)
    return if topup(:fee)

    fee_cents = Array(@dispute[:balance_transactions]).sum { |balance_transaction| balance_transaction[:fee].to_i }
    return unless fee_cents.positive?

    create_topup(:fee, amount_cents: fee_cents, description: "Fee for the lost dispute of #{payment_name}")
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
    Rails.error.unexpected("Charge dispute #{@dispute[:id]} isn't in USD, so it must be handled manually")
    false
  end

  def record_status
    return if payment.stripe_dispute_status.in?(%w[won lost]) && !@dispute[:status].in?(%w[won lost])

    payment.update!(stripe_dispute_status: @dispute[:status])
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

  def create_topup(purpose, amount_cents:, description:)
    StripeTopup.create!(
      amount_cents:,
      statement_descriptor: payment.short_code_memo,
      description:,
      metadata: { stripe_dispute_id: @dispute[:id], purpose:, hcb_code: payment.local_hcb_code.hcb_code }
    )
  end

end
