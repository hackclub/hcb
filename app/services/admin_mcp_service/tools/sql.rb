# frozen_string_literal: true

module AdminMcpService
  module Tools
    # Single read-only SQL query tool backed by AdminMcpService::Sql::Runner.
    class Sql < Base
      tool_name "sql"
      title "Run read-only SQL"
      description <<~DESCRIPTION.squish
        Executes a single read-only PostgreSQL SELECT (or WITH ... SELECT) query
        against cataloged HCB tables. Defaults to compact CSV output (supports csv,
        json, ndjson), applies a DB-level LIMIT (default #{AdminMcpService::Sql::Runner::DEFAULT_LIMIT},
        max #{AdminMcpService::Sql::Runner::MAX_LIMIT}), and returns a signed `next_cursor`
        when more rows remain or the response byte cap is reached. Always inspect
        unfamiliar tables with `schema_overview` and `describe_table` first.
      DESCRIPTION
      input_schema(
        properties: {
          query: {
            type: "string",
            description: "Single read-only PostgreSQL SELECT or WITH ... SELECT statement."
          },
          format: {
            type: "string",
            enum: AdminMcpService::Sql::Runner::FORMATS,
            description: "Output format: csv (default, most compact), json, or ndjson."
          },
          limit: {
            type: "integer",
            minimum: 1,
            maximum: AdminMcpService::Sql::Runner::MAX_LIMIT,
            description: "Max rows per page (default #{AdminMcpService::Sql::Runner::DEFAULT_LIMIT}, max #{AdminMcpService::Sql::Runner::MAX_LIMIT})."
          },
          cursor: {
            type: "string",
            description: "Signed `next_cursor` from a previous `sql` call to fetch the next page."
          }
        },
        required: ["query"]
      )
      annotations(read_only_hint: true, destructive_hint: false, idempotent_hint: true, open_world_hint: false)

      class << self
        private

        def perform(context, query:, format: "csv", limit: AdminMcpService::Sql::Runner::DEFAULT_LIMIT, cursor: nil)
          AdminMcpService::Sql::Runner.run(user: context.user, query:, format:, limit:, cursor:)
        end

        def format_result(result)
          structured = {
            format: result.format,
            columns: result.columns,
            row_count: result.row_count,
            byte_size: result.byte_size,
            has_more: result.has_more,
            next_cursor: result.next_cursor,
            truncated_by_bytes: result.truncated_by_bytes,
            freshness: result.freshness,
            data: result.data
          }.compact

          text = if ["csv", "ndjson"].include?(result.format)
                   meta = {
                     row_count: result.row_count,
                     has_more: result.has_more,
                     next_cursor: result.next_cursor,
                     truncated_by_bytes: result.truncated_by_bytes,
                     as_of: result.freshness[:as_of],
                     replica_lag_seconds: result.freshness[:replica_lag_seconds]
                   }.compact
                   "#{result.data}\n# #{meta.to_json}"
                 else
                   structured.to_json
                 end

          [text, structured, { row_count: result.row_count }]
        end

      end

    end
  end
end
