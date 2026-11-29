# frozen_string_literal: true

module Maintenance
  # fills ledger_id on ACH transfers, checks, wires, and wise transfers made
  # before HasEventLedger started writing it. only empty rows are written, so
  # it's safe to re-run.
  class BackfillTransferLedgersTask < MaintenanceTasks::Task
    MODELS = %w[AchTransfer IncreaseCheck Wire WiseTransfer].freeze

    attribute :model, :string
    validates :model, inclusion: { in: MODELS }

    def collection
      model.constantize.where(ledger_id: nil).includes(event: :ledger)
    end

    def process(transfer)
      transfer.update_columns(ledger_id: transfer.event&.ledger&.id)
    end

  end
end
