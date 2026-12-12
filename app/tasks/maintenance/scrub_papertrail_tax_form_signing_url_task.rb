# frozen_string_literal: true

module Maintenance
  # Tax::Form versions written before signing_url was encrypted (#372) hold the
  # plaintext signing URL. Removes it from both object and object_changes.
  class ScrubPapertrailTaxFormSigningUrlTask < MaintenanceTasks::Task
    KEYS = ["signing_url", "migrated_signing_url"].freeze

    def collection
      PaperTrail::Version
        .where(item_type: "Tax::Form")
        .where("object ?| array[:keys] OR object_changes ?| array[:keys]", keys: KEYS)
    end

    def process(version)
      changes = {}

      [:object, :object_changes].each do |column|
        value = version.public_send(column)
        next unless value.present? && KEYS.any? { |key| value.key?(key) }

        changes[column] = value.except(*KEYS)
      end

      version.update_columns(changes) if changes.any?
    end

  end
end
