# frozen_string_literal: true

module Maintenance
  # Invoices repaying a personal transaction used to be categorized as
  # donations like every other invoice. They now take the category of the
  # charge they repay (see PendingTransactionEngine::CanonicalPendingTransactionService::ImportSingle::Invoice);
  # this recategorizes the transactions of the invoices paid before that,
  # leaving alone any a user has categorized by hand.
  class BackfillPersonalTransactionInvoiceCategoriesTask < MaintenanceTasks::Task
    def collection
      PersonalTransaction.includes(:invoice, :ledger_item)
    end

    def process(personal_transaction)
      slug = personal_transaction.repaid_category&.slug
      invoice = personal_transaction.invoice

      [*invoice.canonical_pending_transactions, *invoice.canonical_transactions].each do |transaction|
        TransactionCategoryService.new(model: transaction).set!(slug:, assignment_strategy: "automatic")
      end
    end

  end
end
