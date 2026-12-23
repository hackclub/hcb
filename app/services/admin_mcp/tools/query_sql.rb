# frozen_string_literal: true

module AdminMcp
  module Tools
    class QuerySql < BaseTool
      tool_name "query_sql"
      description "Run one read-only SELECT over the tables returned by list_sql_schema."
      input_schema(
        properties: CONTEXT_PROPERTIES.merge(
          sql: { type: "string", maxLength: 20_000 },
          max_rows: { type: "integer", minimum: 1, maximum: 2000 }
        ),
        required: ["sql"]
      )

      def self.call(server_context:, **arguments)
        execute_with_logging(server_context:, arguments:) do |context|
          SqlReader.authorize!(context)
          sql = arguments.fetch(:sql)
          raise ArgumentError if sql.bytesize > 20_000

          SqlReader.query(sql, max_rows: arguments.fetch(:max_rows, 500).clamp(1, 2000))
        end
      end

    end
  end
end
