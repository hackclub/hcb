# frozen_string_literal: true

module Maintenance
  # Fills ledger_id on ACH transfers made before HasEventLedger started writing
  # it (https://github.com/hackclub/hcb/issues/14163). Only empty rows are
  # written, so it's safe to re-run.
  class BackfillAchTransferLedgersTask < MaintenanceTasks::Task
    def collection
      AchTransfer.where(ledger_id: nil).includes(event: :ledger)
    end

    def process(ach_transfer)
      ach_transfer.update_columns(ledger_id: ach_transfer.event&.ledger&.id)
    end

  end
end
