# frozen_string_literal: true

module Maintenance
  # When a merchant captured after the authorization expired, the pending card
  # charge had already been declined. CanonicalTransaction is meant to settle
  # it on create, but that callback was being skipped (see the comment on it),
  # and the nightly Settle::Stripe ignored declined charges. That left a
  # declined pending charge on the same ledger item as its settled
  # transaction. Both are fixed now; this settles the ones they missed.
  #
  # This creates the settled mapping directly rather than going through
  # CanonicalPendingTransactionService::Settle. An expired authorization's
  # amount is 0, so the service would see the amounts differ and email the
  # cardholder that a months-old charge "settled". The mapping's callback
  # removes the decline and puts the transaction on the ledger item.
  class SettleDeclinedCapturedStripeChargesTask < MaintenanceTasks::Task
    def collection
      PendingEventMappingEngine::Settle::Stripe.declined_but_captured
    end

    def process(canonical_pending_transaction)
      stripe_authorization_id = canonical_pending_transaction.raw_pending_stripe_transaction.stripe_transaction_id

      CanonicalTransaction
        .joins(hashed_transactions: :raw_stripe_transaction)
        .where(raw_stripe_transactions: { stripe_authorization_id: })
        .find_each do |canonical_transaction|
        CanonicalPendingSettledMapping.create!(canonical_transaction:, canonical_pending_transaction:)
      end
    end

  end
end
