# frozen_string_literal: true

module Maintenance
  # Fills ledger_id on wires made before HasEventLedger started writing
  # it (https://github.com/hackclub/hcb/issues/14163). Only empty rows are
  # written, so it's safe to re-run.
  class BackfillWireLedgersTask < MaintenanceTasks::Task
    def collection
      Wire.where(ledger_id: nil).includes(event: :ledger)
    end

    def process(wire)
      wire.update_columns(ledger_id: wire.event&.ledger&.id)
    end

  end
end
