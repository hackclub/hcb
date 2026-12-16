# frozen_string_literal: true

module Maintenance
  # Copies each repayment's one allocation onto the repayment, ahead of
  # repayments being read from their own columns.
  #
  # Run it once this release is fully deployed: from then on
  # Repayment::Allocation keeps the copy in step, so a run after that catches
  # every repayment made before, including those the previous release made
  # while both ran side by side. The next release's migration checks none are
  # left.
  class BackfillRepaymentRepaidLedgerItemsTask < MaintenanceTasks::Task
    def collection
      Repayment.where(ledger_item_id: nil)
    end

    def process(repayment)
      # Raises, pausing the run, unless there's exactly one.
      allocation = repayment.allocations.sole
      repayment.update_columns(ledger_item_id: allocation.ledger_item_id, amount_cents: allocation.amount_cents, previous_categories: allocation.previous_categories)
    end

  end
end
