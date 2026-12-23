# frozen_string_literal: true

module AdminMcp
  module Server
    class Whoami < BaseTool
      tool_name "whoami"
      description "Returns the user and staff capabilities of this HCB Admin MCP connection."
      input_schema(
        properties: {
          intent: { type: "string", description: "Optional goal for this call." },
          sequence_id: { type: "string", description: "Optional correlation ID for related calls." },
        }
      )
      annotations(read_only_hint: true, destructive_hint: false, idempotent_hint: true, open_world_hint: false)

      def self.call(server_context:, **arguments)
        execute_with_logging(server_context:, arguments:) do |context|
          {
            user_id: context.user.public_id,
            staff_read: context.staff_read?,
            staff_write: context.staff_write?,
          }
        end
      end

    end

    TOOLS = [
      Whoami,
      Tools::ListRecords,
      Tools::GetRecord,
      Tools::TriageQueue,
      Tools::ListSqlSchema,
      Tools::QuerySql,
      Tools::RequestSensitiveDataAccess,
      Tools::GetSensitiveData,
      Tools::RequestActions,
      Tools::GetRequestStatus,
      Tools::ReportCapabilityGap,
    ].freeze

    def self.build(connection:)
      MCP::Server.new(
        name: "hcb-admin",
        title: "HCB Admin",
        version: "0.1.0",
        tools: TOOLS,
        server_context: { admin_mcp: Context.new(connection:) },
        input_required_legacy_shim: false
      )
    end

  end
end
