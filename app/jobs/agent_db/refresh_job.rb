# frozen_string_literal: true

module AgentDb
  # Redoes the rows that depend on records that were just saved.
  class RefreshJob < ApplicationJob
    queue_as :low

    # `direct` is { table name => source IDs } the Watcher read off the
    # record itself, for what can't be found again once the save is done.
    def perform(model_name, ids, direct = {})
      return unless AgentDb.enabled?

      AgentDb.tables.each do |table|
        refresher = Refresher.new(table)
        source_ids = refresher.source_ids_for(model_name, ids) | Array(direct[table.table_name])
        refresher.refresh(source_ids) if source_ids.any?
      end
    end

  end
end
