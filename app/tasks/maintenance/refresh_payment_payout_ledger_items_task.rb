# frozen_string_literal: true

module Maintenance
  # Payments no longer require receipts (see Ledger::Item#payment_payout?), but
  # receipt_required is cached on the ledger item. Refreshing the items of
  # payment payouts that still require one recomputes it.
  class RefreshPaymentPayoutLedgerItemsTask < MaintenanceTasks::Task
    def collection
      Ledger::Item.where(receipt_required: true).where(
        Payment::Attempt.where("payment_attempts.payout_type = ledger_items.linked_object_type AND payment_attempts.payout_id = ledger_items.linked_object_id").arel.exists
      )
    end

    def process(ledger_item)
      ledger_item.refresh!
    end

  end
end
