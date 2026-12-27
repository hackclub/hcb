# frozen_string_literal: true

module Maintenance
  # Column ACH transactions from Gusto are now categorized as they're imported
  # (see TransactionCategoryService#sync_from_gusto!); this does the same for
  # the pending ones imported before that. BackfillSettledGustoCategoriesTask
  # does the settled ones, and the two can run in either order.
  class BackfillPendingGustoCategoriesTask < MaintenanceTasks::Task
    def collection
      CanonicalPendingTransaction
        .where.not(raw_pending_column_transaction_id: nil)
        .where("canonical_pending_transactions.memo ILIKE 'GUSTO %'")
        .where.not(id: TransactionCategoryMapping.where(categorizable_type: "CanonicalPendingTransaction").select(:categorizable_id))
    end

    def process(canonical_pending_transaction)
      TransactionCategoryService
        .new(model: canonical_pending_transaction)
        .sync_from_gusto!
    end

  end
end
