# frozen_string_literal: true

module PendingEventMappingEngine
  module Settle
    class Stripe
      # A merchant can capture after the authorization expired or was reversed.
      # By then Decline::Stripe has already declined the pending transaction
      # (e.g. an expired authorization's amount drops to 0), so `unsettled` no
      # longer includes it. These get settled too:
      # CanonicalPendingSettledMapping removes the decline mapping.
      def self.declined_but_captured
        CanonicalPendingTransaction.stripe.declined
                                   .where.missing(:canonical_pending_settled_mappings)
                                   .joins(:raw_pending_stripe_transaction)
                                   .where(raw_pending_stripe_transactions: {
                                            stripe_transaction_id: RawStripeTransaction.where.not(stripe_authorization_id: nil).select(:stripe_authorization_id)
                                          })
      end

      def run
        unsettled.find_each(batch_size: 100) { |cpt| settle!(cpt) }
        self.class.declined_but_captured.find_each(batch_size: 100) { |cpt| settle!(cpt) }
      end

      def settle!(cpt)
        stripe_authorization_id = cpt.raw_pending_stripe_transaction.stripe_transaction_id

        raw_stripe_transactions = RawStripeTransaction.where(stripe_authorization_id:)

        raw_stripe_transactions.each do |rst|
          # 1. lookup canonical
          rst.hashed_transactions.each do |ht|
            ct = ht.canonical_transaction

            next unless ct

            # 2. mark no longer pending
            CanonicalPendingTransactionService::Settle.new(
              canonical_transaction: ct,
              canonical_pending_transaction: cpt
            ).run!
          end
        end
      end

      private

      def unsettled
        CanonicalPendingTransaction.unsettled.stripe
      end

    end
  end
end
