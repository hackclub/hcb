# frozen_string_literal: true

module Maintenance
  # Column ACH transactions from Gusto are now categorized as they're imported
  # (see TransactionCategoryService#sync_from_gusto!); this does the same for
  # the settled ones imported before that. BackfillPendingGustoCategoriesTask
  # does the pending ones, and the two can run in either order.
  class BackfillSettledGustoCategoriesTask < MaintenanceTasks::Task
    def collection
      CanonicalTransaction
        .where(transaction_source_type: "RawColumnTransaction")
        .where("canonical_transactions.memo ILIKE 'GUSTO %'")
        .where.not(id: TransactionCategoryMapping.where(categorizable_type: "CanonicalTransaction").select(:categorizable_id))
    end

    def process(canonical_transaction)
      TransactionCategoryService
        .new(model: canonical_transaction)
        .sync_from_gusto!
    end

  end
end
