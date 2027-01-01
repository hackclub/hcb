# frozen_string_literal: true

module Maintenance
  # Caches each categorized transaction's category and assignment strategy
  # onto its ledger item (Ledger::Item#category and
  # #category_assignment_strategy), which refresh! and
  # TransactionCategoryMapping keep current from here on. Only items with a
  # category mapping on one of their transactions are visited; every other item
  # stays uncategorized.
  class BackfillLedgerItemCategoriesTask < MaintenanceTasks::Task
    def collection
      settled = CanonicalTransaction.where(id: TransactionCategoryMapping.where(categorizable_type: "CanonicalTransaction").select(:categorizable_id))
      pending = CanonicalPendingTransaction.where(id: TransactionCategoryMapping.where(categorizable_type: "CanonicalPendingTransaction").select(:categorizable_id))

      Ledger::Item.where(id: settled.select(:ledger_item_id)).or(Ledger::Item.where(id: pending.select(:ledger_item_id)))
    end

    def process(ledger_item)
      ledger_item.refresh_category!
    end

  end
end
