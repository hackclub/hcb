# frozen_string_literal: true

# Deprecated: CardChargeMailer sends these emails now. This stays until the
# emails already in the queue have sent, then it gets removed.
class CanonicalPendingTransactionMailer < ApplicationMailer
  include HcbCodeHelper # for attach_receipt_url

  def notify_approved
    @cpt = CanonicalPendingTransaction.find(params[:canonical_pending_transaction_id])
    @user = @cpt.stripe_card.user

    return unless @user.email_charge_notifications_enabled?

    @upload_url = attach_receipt_url(@cpt.local_hcb_code)

    to = @cpt.stripe_card.user.email_address_with_name
    subject = "#{@cpt.ledger_item&.receipt_required? ? "Upload a receipt for your transaction" : "New transaction"} at #{@cpt.smart_memo}"
    reply_to = HcbCode.find_or_create_by(hcb_code: @cpt.hcb_code).receipt_upload_email

    mail to:, subject:, reply_to:
  end

  def notify_settled
    @cpt = CanonicalPendingTransaction.find(params[:canonical_pending_transaction_id])
    @ct = CanonicalTransaction.find(params[:canonical_transaction_id])
    @user = @cpt.stripe_card.user

    return unless @user.email_charge_notifications_enabled?

    @upload_url = attach_receipt_url(@cpt.local_hcb_code)

    to = @cpt.stripe_card.user.email_address_with_name
    subject = "#{@cpt.smart_memo} settled at #{ApplicationController.helpers.render_money(@ct.amount)}."
    reply_to = HcbCode.find_or_create_by(hcb_code: @cpt.hcb_code).receipt_upload_email

    mail to:, subject:, reply_to:
  end

  def notify_declined
    @cpt = CanonicalPendingTransaction.find(params[:canonical_pending_transaction_id])
    @card = @cpt.raw_pending_stripe_transaction.stripe_card
    @event = @cpt.event
    @user = @card.user

    return unless @user.email_charge_notifications_enabled?
    return if @card.canceled? && @card.canceled_at < 1.month.ago

    @merchant = @cpt.raw_pending_stripe_transaction.stripe_transaction["merchant_data"]["name"]

    mail to: @user.email_address_with_name,
         subject: "Purchase declined at #{@merchant}"
  end

end
