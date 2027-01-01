# frozen_string_literal: true

module PendingTransactionEngine
  module CanonicalPendingTransactionService
    module ImportSingle
      class OutgoingAch
        def initialize(raw_pending_outgoing_ach_transaction:)
          @rpoct = raw_pending_outgoing_ach_transaction
        end

        def run
          attrs = {
            date: @rpoct.date,
            memo: @rpoct.memo,
            amount_cents: @rpoct.amount_cents,
            raw_pending_outgoing_ach_transaction_id: @rpoct.id
          }

          ActiveRecord::Base.transaction do
            cpt = ::CanonicalPendingTransaction.create!(attrs)

            # A scheduled transfer only gets its pending transaction here, once
            # it's sent, so the category picked on the form is applied now.
            slug = @rpoct.ach_transfer.transaction_category_slug
            TransactionCategoryService.new(model: cpt).set!(slug:, assignment_strategy: "manual") if slug

            cpt
          end
        end

      end
    end
  end
end
