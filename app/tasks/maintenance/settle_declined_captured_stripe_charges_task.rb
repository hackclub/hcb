# frozen_string_literal: true

module Maintenance
  # When a merchant captured after the authorization expired, Decline::Stripe
  # had already declined the pending card charge, and Settle::Stripe skipped
  # declined charges. That left a declined pending charge next to a settled
  # transaction. Settle::Stripe now settles these; this fixes the old ones.
  class SettleDeclinedCapturedStripeChargesTask < MaintenanceTasks::Task
    def collection
      PendingEventMappingEngine::Settle::Stripe.declined_but_captured
    end

    def process(canonical_pending_transaction)
      PendingEventMappingEngine::Settle::Stripe.new.settle!(canonical_pending_transaction)
    end

  end
end
