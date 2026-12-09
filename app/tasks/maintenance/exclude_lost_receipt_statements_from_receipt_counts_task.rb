# frozen_string_literal: true

module Maintenance
  # Recounts Ledger::Item#receipt_count on items with a lost receipt statement,
  # which until now counted as a receipt: the transaction showed "1 receipt
  # added" instead of "Marked no/lost receipt", and the count stayed one too
  # high once a real receipt was uploaded.
  #
  # Writes with update_column so only the count changes: a full refresh! would
  # rewrite every other cached column and leave a PaperTrail version behind on
  # every item.
  class ExcludeLostReceiptStatementsFromReceiptCountsTask < MaintenanceTasks::Task
    def collection
      Ledger::Item.where(id: Receipt.lost_receipt_statement.where(receiptable_type: "Ledger::Item").select(:receiptable_id))
    end

    def process(ledger_item)
      # Private on Ledger::Item, but reused rather than reimplemented here so
      # this can't drift from refresh!.
      receipt_count = ledger_item.send(:calculate_receipt_count)

      ledger_item.update_column(:receipt_count, receipt_count) if ledger_item.receipt_count != receipt_count
    end

  end
end
