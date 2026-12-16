# frozen_string_literal: true

module Maintenance
  # Column ACH transactions from Gusto are now categorized as they're imported
  # (see TransactionCategoryService#sync_from_gusto!); this does the same for
  # the ones imported before that, settled and pending.
  #
  # It works item by item and skips any item where a transaction already has a
  # category. BreakdownEngine::MoneyFlow counts an item under every category
  # its transactions carry, so giving the pending transaction the Gusto
  # category when the settled one was categorized by hand as something else
  # would count the item twice.
  class BackfillGustoCategoriesTask < MaintenanceTasks::Task
    def collection
      Ledger::Item
        .where(id: CanonicalTransaction.where(transaction_source_type: "RawColumnTransaction").where("canonical_transactions.memo ILIKE 'GUSTO %'").select(:ledger_item_id))
        .or(Ledger::Item.where(id: CanonicalPendingTransaction.where.not(raw_pending_column_transaction_id: nil).where("canonical_pending_transactions.memo ILIKE 'GUSTO %'").select(:ledger_item_id)))
        .where.not(id: categorized(CanonicalTransaction))
        .where.not(id: categorized(CanonicalPendingTransaction))
    end

    def process(ledger_item)
      transactions = ledger_item.canonical_transactions.to_a + ledger_item.canonical_pending_transactions.to_a
      return if transactions.any? { |transaction| transaction.category_mapping.present? }

      transactions.each do |transaction|
        TransactionCategoryService.new(model: transaction).sync_from_gusto!
      end
    end

    private

    # Without the nil check, one categorized transaction with no ledger item
    # would put a NULL in the NOT IN list and exclude every item.
    def categorized(model)
      model
        .where(id: TransactionCategoryMapping.where(categorizable_type: model.name).select(:categorizable_id))
        .where.not(ledger_item_id: nil)
        .select(:ledger_item_id)
    end

  end
end
