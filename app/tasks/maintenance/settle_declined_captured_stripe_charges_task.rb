# frozen_string_literal: true

module Maintenance
  # When a merchant captured after the authorization expired, the pending card
  # charge had already been declined. CanonicalTransaction is meant to settle
  # it on create, but that callback was being skipped (see the comment on it),
  # and the nightly Settle::Stripe ignored declined charges. That left a
  # declined pending charge on the same ledger item as its settled
  # transaction. Both are fixed now; this settles the ones they missed.
  class SettleDeclinedCapturedStripeChargesTask < MaintenanceTasks::Task
    def collection
      PendingEventMappingEngine::Settle::Stripe.declined_but_captured
    end

    def process(canonical_pending_transaction)
      PendingEventMappingEngine::Settle::Stripe.new.settle!(canonical_pending_transaction)
    end

  end
end
