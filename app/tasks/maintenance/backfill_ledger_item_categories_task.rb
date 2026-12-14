# frozen_string_literal: true

module Maintenance
  # Caches each categorized transaction's category onto its ledger item
  # (Ledger::Item#category, #automatic_category and #manual_category), which
  # refresh! keeps current from here on. Only items with a category mapping on
  # one of their transactions are visited; every other item's columns stay nil.
  #
  # Writes with update_columns so only the categories change: a full refresh!
  # would rewrite every other cached column and leave a PaperTrail version
  # behind on every item.
  class BackfillLedgerItemCategoriesTask < MaintenanceTasks::Task
    def collection
      settled = CanonicalTransaction.where(id: TransactionCategoryMapping.where(categorizable_type: "CanonicalTransaction").select(:categorizable_id))
      pending = CanonicalPendingTransaction.where(id: TransactionCategoryMapping.where(categorizable_type: "CanonicalPendingTransaction").select(:categorizable_id))

      Ledger::Item.where(id: settled.select(:ledger_item_id)).or(Ledger::Item.where(id: pending.select(:ledger_item_id)))
    end

    def process(ledger_item)
      # Private on Ledger::Item, but reused rather than reimplemented here so
      # this can't drift from refresh!.
      manual_category = ledger_item.send(:calculate_manual_category)
      automatic_category = ledger_item.send(:calculate_automatic_category)
      category = manual_category || automatic_category

      return if ledger_item.manual_category == manual_category && ledger_item.automatic_category == automatic_category && ledger_item.category == category

      ledger_item.update_columns(manual_category:, automatic_category:, category:)
    end

  end
end
