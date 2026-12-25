# frozen_string_literal: true

module AdminMcp
  module Tools
    class ListSqlSchema < BaseTool
      tool_name "list_sql_schema"
      description "List the curated tables and columns available to unrestricted staff for read-only SQL."
      input_schema(properties: CONTEXT_PROPERTIES)

      def self.call(server_context:, **arguments)
        execute_with_logging(server_context:, arguments:) do |context|
          SqlReader.authorize!(context)
          { tables: SqlReader.schema }
        end
      end

    end
  end
end
