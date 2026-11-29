# frozen_string_literal: true

module Maintenance
  # Fills ledger_id on Wise transfers made before HasEventLedger started writing
  # it (https://github.com/hackclub/hcb/issues/14163). Only empty rows are
  # written, so it's safe to re-run.
  class BackfillWiseTransferLedgersTask < MaintenanceTasks::Task
    def collection
      WiseTransfer.where(ledger_id: nil).includes(event: :ledger)
    end

    def process(wise_transfer)
      wise_transfer.update_columns(ledger_id: wise_transfer.event&.ledger&.id)
    end

  end
end
