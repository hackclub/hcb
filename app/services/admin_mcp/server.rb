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
      Tools::GetUsageLogs,
      Tools::ProposeServerImprovement,
    ].freeze

    def self.build(connection:, base_url: nil, session_key: "")
      context = Context.new(connection:, base_url:)
      MCP::Server.new(
        name: "hcb-admin",
        title: "HCB Admin",
        version: "0.1.0",
        tools: TOOLS,
        resources: Resources::STATIC.dup,
        resource_templates: Resources::TEMPLATES.dup,
        capabilities: MCP::Server::Capabilities.new.tap do |capabilities|
          capabilities.support_tools
          capabilities.support_resources_subscribe
        end,
        server_context: { admin_mcp: context },
        input_required_legacy_shim: false
      ).tap do |server|
        server.resources_read_handler { |params| Resources.read(params.fetch(:uri), context:) }
        server.resources_subscribe_handler { |params| ResourceSubscription.subscribe!(params.fetch(:uri), context:, session_key:) }
        server.resources_unsubscribe_handler { |params| ResourceSubscription.unsubscribe!(params.fetch(:uri), context:, session_key:) }
      end
    end

  end
end
