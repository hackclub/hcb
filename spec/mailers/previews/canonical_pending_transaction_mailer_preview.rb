# frozen_string_literal: true

class CanonicalPendingTransactionMailerPreview < ActionMailer::Preview
  def notify_approved
    # @cpt = CanonicalPendingTransaction.stripe.last
    @cpt = CanonicalPendingTransaction.stripe.last

    CanonicalPendingTransactionMailer.with(
      canonical_pending_transaction_id: @cpt.id,
    ).notify_approved
  end

  def notify_declined
    # @cpt = CanonicalPendingTransaction.stripe.last
    @cpt = CanonicalPendingTransaction.stripe.last

    CanonicalPendingTransactionMailer.with(
      canonical_pending_transaction_id: @cpt.id,
    ).notify_declined
  end

end
