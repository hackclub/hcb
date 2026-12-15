# frozen_string_literal: true

module PendingEventMappingEngine
  module Settle
    module Single
      class Stripe
        def initialize(canonical_transaction:)
          @canonical_transaction = canonical_transaction
        end

        def run
          # A force capture has no authorization, so no pending transaction.
          stripe_authorization_id = @canonical_transaction.raw_stripe_transaction.stripe_authorization_id
          return if stripe_authorization_id.blank?

          cpt = RawPendingStripeTransaction.find_by(stripe_transaction_id: stripe_authorization_id)&.canonical_pending_transaction

          # Like PendingEventMappingEngine::Settle::Stripe, only settle a charge
          # once: refunds and later captures land on one that's already settled.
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
