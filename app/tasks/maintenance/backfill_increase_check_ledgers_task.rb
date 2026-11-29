# frozen_string_literal: true

module Maintenance
  # Fills ledger_id on checks made before HasEventLedger started writing
  # it (https://github.com/hackclub/hcb/issues/14163). Only empty rows are
  # written, so it's safe to re-run.
  class BackfillIncreaseCheckLedgersTask < MaintenanceTasks::Task
    def collection
      IncreaseCheck.where(ledger_id: nil).includes(event: :ledger)
    end

    def process(increase_check)
      increase_check.update_columns(ledger_id: increase_check.event&.ledger&.id)
    end

  end
end
