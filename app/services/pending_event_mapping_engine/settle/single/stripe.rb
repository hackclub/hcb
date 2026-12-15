# frozen_string_literal: true

module PendingEventMappingEngine
  module Settle
    module Single
      class Stripe
        def initialize(canonical_transaction:)
          @canonical_transaction = canonical_transaction
        end

        def run
          raw_pending_stripe_transaction = RawPendingStripeTransaction.find_by(stripe_transaction_id: @canonical_transaction.raw_stripe_transaction.stripe_authorization_id)
          return if raw_pending_stripe_transaction.nil?

          cpt = raw_pending_stripe_transaction.canonical_pending_transaction
          # A refund or later capture arrives after the charge's first capture
          # settled it. Leave those alone, like PendingEventMappingEngine::Settle::Stripe.
          return if cpt.nil? || cpt.settled?

          CanonicalPendingTransactionService::Settle.new(
            canonical_transaction: @canonical_transaction,
            canonical_pending_transaction: cpt
          ).run!
        end

      end
    end
  end
end
