# frozen_string_literal: true

module PendingTransactionEngine
  module CanonicalPendingTransactionService
    module ImportSingle
      class Invoice
        def initialize(raw_pending_invoice_transaction:)
          @raw_pending_invoice_transaction = raw_pending_invoice_transaction
        end

        def run
          return existing_canonical_pending_transaction if existing_canonical_pending_transaction

          attrs = {
            date: @raw_pending_invoice_transaction.date,
            memo: @raw_pending_invoice_transaction.memo,
            amount_cents: @raw_pending_invoice_transaction.amount_cents,
            raw_pending_invoice_transaction_id: @raw_pending_invoice_transaction.id,
            fronted: true,
            fee_waived: fee_waived?
          }
          cpt = ::CanonicalPendingTransaction.create!(attrs)

          TransactionCategoryService.new(model: cpt).set!(slug: category_slug, assignment_strategy: "automatic")

          cpt
        end

        private

        # An invoice repaying a personal transaction isn't a donation: it takes
        # the category of the charge it repays (or none, if that has none).
        def category_slug
          return "donations" unless personal_transaction

          personal_transaction.repaid_category&.slug
        end

        def personal_transaction
          @raw_pending_invoice_transaction.invoice&.personal_transaction
        end

        def existing_canonical_pending_transaction
          @existing_canonical_pending_transaction ||= ::CanonicalPendingTransaction.where(raw_pending_invoice_transaction_id: @raw_pending_invoice_transaction.id).first
        end

        def fee_waived?
          personal_transaction.present?
        end

      end
    end
  end
end
