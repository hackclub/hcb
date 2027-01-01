# frozen_string_literal: true

module AgentDb
  module Tools
    class RefreshRecord < Base
      tool_name "refresh_record"
      title "Re-read records from HCB now"
      description "Re-reads up to 50 records from HCB this instant and returns their current rows. Use it before relying on something that may have just changed, like whether a transfer is still pending. Give the table and the rows' `id` values."
      input_schema(
        properties: {
          table: { type: "string", description: "The table's name." },
          ids: { type: "array", items: { type: "string" }, maxItems: 50, description: "The rows' id values, like org_Xk3p." },
        },
        required: ["table", "ids"]
      )
      annotations(read_only_hint: true, destructive_hint: false, idempotent_hint: true, open_world_hint: false)

      class << self
        private

        def perform(context, table:, ids:)
          tier = tier!(context)
          definition = AgentDb.tables.find { |candidate| candidate.table_name == table && candidate.visible_to_tier?(tier) }
          raise AgentDb::Query::Rejected, "No table named #{table}." if definition.nil?
          raise AgentDb::Query::Rejected, "Give at most 50 ids." if ids.size > 50

          # Only rows the caller can already see are re-read: the IDs are
          # looked up through their own view first.
          quoted = ids.map { |id| ActiveRecord::Base.connection.quote(id.to_s) }.join(", ")
          refresher = Refresher.new(definition)
          query = AgentDb::Query.new(user: context.user, tier:)
          visible = []

          result = logged(context, tool: "refresh_record", tier:, goal: "#{table}: #{ids.join(", ")}") do
            visible = query.run("SELECT id FROM #{table} WHERE id IN (#{quoted})", max_rows: 50).rows.flatten
            refresher.refresh(refresher.source_ids_of(visible))

            query.run("SELECT * FROM #{table} WHERE id IN (#{quoted})", max_rows: 50)
          end

          result.as_json.merge(not_found: ids - visible)
        end

      end

    end
  end
end
