# frozen_string_literal: true

class CardChargeMailer < ApplicationMailer
  include HcbCodeHelper # for attach_receipt_url

  # Reversals of smaller charges, such as the $0 authorizations merchants use
  # to verify a card, aren't worth an email.
  MINIMUM_AMOUNT_CENTS = 1_00

  def approved
    @cpt = params[:canonical_pending_transaction]
    @user = @cpt.stripe_card.user

    return unless @user.email_charge_notifications_enabled?

    @upload_url = attach_receipt_url(@cpt.local_hcb_code)

    subject = "#{@cpt.ledger_item&.receipt_required? ? "Upload a receipt for your transaction" : "New transaction"} at #{@cpt.smart_memo}"
    reply_to = HcbCode.find_or_create_by(hcb_code: @cpt.hcb_code).receipt_upload_email

    mail to: @user.email_address_with_name, subject:, reply_to:
  end

  def declined
    @cpt = params[:canonical_pending_transaction]
    @card = @cpt.raw_pending_stripe_transaction.stripe_card
    @event = @cpt.event
    @user = @card.user

    return unless @user.email_charge_notifications_enabled?
    return if @card.canceled? && @card.canceled_at < 1.month.ago

    stripe_transaction = @cpt.raw_pending_stripe_transaction.stripe_transaction
    @merchant = stripe_transaction["merchant_data"]["name"]
    @reason = stripe_transaction["request_history"][0]&.[]("reason")
    @webhook_declined_reason = stripe_transaction.dig("metadata", "declined_reason")
    @failed_verification_checks = stripe_transaction["verification_data"].select { |k, v| k.end_with?("check") && v == "mismatch" }.keys

    mail to: @user.email_address_with_name, subject: "Purchase declined at #{@merchant}"
  end

  def reversed
    @ledger_item = params[:ledger_item]
    @card_charge = @ledger_item.linked_object
    # Every card charge is on a card HCB issued, so the item always resolves
    # to the cardholder. There's deliberately no nil guard: a charge with no
    # cardholder means something upstream broke, and that should fail loudly.
    @user = @ledger_item.author

    return unless @user.email_charge_notifications_enabled?
    return if @card_charge.amount_cents < MINIMUM_AMOUNT_CENTS

    @merchant_name = @card_charge.merchant_data&.dig("name") || "the merchant"
    @failed_verification_checks = @card_charge.failed_verification_checks

    mail to: @user.email_address_with_name, subject: "Your charge at #{@merchant_name} was reversed"
  end

  # A settled charge whose amount changed afterwards, such as a partial refund
  # or a merchant capturing more later.
  def amount_updated
    @ledger_item = params[:ledger_item]
    @card_charge = @ledger_item.linked_object
    @user = @ledger_item.author

    return unless @user.email_charge_notifications_enabled?

    previous_amount_cents = params[:previous_amount_cents]
    amount_cents = params[:amount_cents]

    @refunded = amount_cents.abs < previous_amount_cents.abs
    @merchant_name = @card_charge.merchant_data&.dig("name") || "the merchant"
    @previous_amount = ApplicationController.helpers.render_money(previous_amount_cents.abs)
    @amount = ApplicationController.helpers.render_money(amount_cents.abs)

    mail to: @user.email_address_with_name, subject: "Your charge at #{@merchant_name} was updated from #{@previous_amount} to #{@amount}"
  end

  def settled
    @ledger_item = params[:ledger_item]
    @user = @ledger_item.author

    return unless @user.email_charge_notifications_enabled?

    @cpt = @ledger_item.canonical_pending_transactions.stripe.first
    return if @cpt.nil?

    # The amount when the email was enqueued, in case the item has changed since.
    @amount_cents = params[:amount_cents]

    # compare against the hold rather than the items previous amount
    return if @amount_cents >= 0 || @amount_cents == @cpt.amount_cents

    @upload_url = attach_receipt_url(@cpt.local_hcb_code)
    reply_to = HcbCode.find_or_create_by(hcb_code: @cpt.hcb_code).receipt_upload_email

    mail to: @user.email_address_with_name, reply_to:, subject: "#{@cpt.smart_memo} settled at #{ApplicationController.helpers.render_money(@amount_cents)}."
  end

end
