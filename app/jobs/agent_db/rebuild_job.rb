# frozen_string_literal: true

module AgentDb
  # Nightly: regenerates every table from scratch. This is what catches
  # changes that skipped both callbacks and updated_at, and deleted records.
  class RebuildJob < ApplicationJob
    queue_as :low

    def perform(table_name = nil)
      return unless AgentDb.enabled?

      Schema.sync!
      tables = table_name ? [AgentDb.table(table_name)] : AgentDb.tables
      tables.each do |table|
        Refresher.new(table).rebuild!
      rescue => e
        Rails.error.report(e, handled: true, context: { agent_table: table.table_name })
      end
    end

  end
end
