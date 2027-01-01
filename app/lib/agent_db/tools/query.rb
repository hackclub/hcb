# frozen_string_literal: true

module AgentDb
  module Tools
    class Query < Base
      tool_name "query_data"
      title "Query HCB's data"
      description <<~TEXT.squish
        Runs one read-only PostgreSQL SELECT over HCB's data and returns the rows. Joins, CTEs, window functions and
        aggregates all work. Use describe_data first for the tables and columns. The data is a copy that's usually
        seconds to a few minutes behind HCB; the result says how old each table it read is. Results are cut off at
        max_rows, so count and total in SQL rather than by reading rows. Every row has a `url` to its page in HCB:
        include it when you report a record, so a person can check.
      TEXT
      input_schema(
        properties: {
          sql: { type: "string", description: "One SELECT statement." },
          goal: { type: "string", description: "What you're trying to find out for the person, in a sentence. Kept with the query to improve these tables." },
          max_rows: { type: "integer", minimum: 1, maximum: AgentDb::Query::MAX_ROWS, description: "Rows to return at most. Default #{AgentDb::Query::DEFAULT_ROWS}." },
        },
        required: ["sql", "goal"]
      )
      annotations(read_only_hint: true, destructive_hint: false, idempotent_hint: true, open_world_hint: false)

      class << self
        private

        def perform(context, sql:, goal:, max_rows: AgentDb::Query::DEFAULT_ROWS)
          tier = tier!(context)
          logged(context, tool: "query_data", tier:, goal:, sql:) do
            AgentDb::Query.new(user: context.user, tier:).run(sql, max_rows:)
          end.as_json
        end

      end

    end
  end
end
