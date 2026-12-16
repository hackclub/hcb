# frozen_string_literal: true

module Maintenance
  # One-time backfill: give every legal entity created before LegalEntity
  # started creating its own ledger a primary ledger.
  class BackfillLegalEntityLedgersTask < MaintenanceTasks::Task
    def collection
      LegalEntity.where.missing(:ledger)
    end

    def process(legal_entity)
      Ledger.create!(primary: true, legal_entity:)
    rescue ActiveRecord::RecordNotUnique
      # Already has one (created since the collection was read).
    end

  end
end
