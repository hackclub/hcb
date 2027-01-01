# frozen_string_literal: true

module AgentDb
  module Tools
    class Describe < Base
      tool_name "describe_data"
      title "Describe HCB's data"
      description "Lists the tables query_data can read, or one table's columns in full: what each means, what it links to, and which columns exist in HCB but are hidden from you. Call this before writing SQL."
      input_schema(properties: { table: { type: "string", description: "A table's name, for its columns in full. Leave out to list every table." } })
      annotations(read_only_hint: true, destructive_hint: false, idempotent_hint: true, open_world_hint: false)

      class << self
        private

        def perform(context, table: nil)
          tier = tier!(context)
          logged(context, tool: "describe_data", tier:, goal: table) { Catalog.describe(tier, table_name: table.presence) }
        end

      end

    end
  end
end
