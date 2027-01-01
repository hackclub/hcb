# frozen_string_literal: true

module AgentDb
  # Every minute: picks up records saved since the last sweep, including the
  # ones no callback saw. Also what moves each table's fresh_as_of forward.
  class SweepJob < ApplicationJob
    queue_as :low

    def perform
      return unless AgentDb.enabled?

      AgentDb.tables.each do |table|
        Refresher.new(table).sweep!
      rescue => e
        Rails.error.report(e, handled: true, context: { agent_table: table.table_name })
      end

      # Once every table has what changed, check the ones that are derived
      # from others against them.
      AgentDb.tables.each do |table| # rubocop:disable Style/CombinableLoops -- every sweep first
        Refresher.new(table).reconcile!
      rescue => e
        Rails.error.report(e, handled: true, context: { agent_table: table.table_name })
      end
    end

  end
end
