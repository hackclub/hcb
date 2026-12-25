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

    def self.build(connection:, base_url: nil, session_key: "", started_at: Process.clock_gettime(Process::CLOCK_MONOTONIC))
      context = Context.new(connection:, base_url:)
      MCP::Server.new(
        name: "hcb-admin",
        title: "HCB Admin",
        version: "0.1.0",
        tools: TOOLS,
        configuration: MCP::Configuration.new(
          around_request: ->(data, &dispatch) do
            start = Process.clock_gettime(Process::CLOCK_MONOTONIC)
            begin
              dispatch.call
            ensure
              log_validation_failure(data, context:, start:)
            end
          end,
          exception_reporter: ->(error, details) { log_unknown_tool(error, details[:request], context:, started_at:) }
        ),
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

    def self.log_unknown_tool(error, request, context:, started_at:)
      return unless error.is_a?(MCP::Server::RequestHandlerError) && error.error_type == :invalid_params

      request = JSON.parse(request, symbolize_names: true) if request.is_a?(String)
      return unless request.is_a?(Hash) && request[:method] == "tools/call"

      parameters = request[:params]
      return unless parameters.is_a?(Hash)

      name = parameters[:name]
      return unless name.is_a?(String) && name.present? && TOOLS.none? { |tool| tool.name_value == name }

      arguments = parameters[:arguments]
      BaseTool.log_call_for(
        context:, tool_name: Redactor.redact_arguments(name), arguments: arguments.is_a?(Hash) ? arguments : {},
        duration_ms: BaseTool.elapsed_ms(started_at), error_code: "unknown_tool",
        metadata: { validation_message: "The requested tool is not available" }
      )
    rescue JSON::ParserError
      nil
    end

    def self.log_validation_failure(data, context:, start:)
      return unless data[:method] == "tools/call" && data[:error].in?(%i[invalid_schema missing_required_arguments invalid_params])

      tool = TOOLS.find { |entry| entry.name_value == data[:tool_name] }
      return unless tool

      duration_ms = BaseTool.elapsed_ms(start)
      arguments = data[:tool_arguments] || {}
      message = case data[:error]
                when :missing_required_arguments
                  "Missing required arguments: #{tool.input_schema.missing_required_arguments(arguments).join(', ')}"
                when :invalid_params then "Invalid arguments: expected an object"
                else "Invalid arguments: input did not match the tool schema"
                end
      tool.log_call(context:, arguments:, duration_ms:, error_code: "invalid_argument", metadata: { validation_message: message })
    end

  end
end
