# frozen_string_literal: true

module AdminMcp
  class BaseTool < MCP::Tool
    CONTEXT_PROPERTIES = { intent: { type: "string" }, sequence_id: { type: "string" } }.freeze
    RECORD_ID = { type: ["string", "integer"] }.freeze

    def self.execute_with_logging(server_context:, arguments:, metadata: {})
      context = server_context.fetch(:admin_mcp)
      started_at = Process.clock_gettime(Process::CLOCK_MONOTONIC)

      begin
        payload = yield context
        response = MCP::Tool::Response.new([{ type: "text", text: payload.to_json }], structured_content: payload)
      rescue => error
        error_code = case error
                     when ActiveRecord::RecordNotFound then "not_found"
                     when Authz::NotAuthorized then "not_authorized"
                     when ArgumentError, ActiveRecord::RecordInvalid then "invalid_argument"
                     else "internal_error"
                     end
        details = { error: error_code }
        details[:hint] = error.message if error.is_a?(SqlReader::UnsupportedRelation)
        response = MCP::Tool::Response.new([{ type: "text", text: details.to_json }], error: true)
      end

      duration_ms = ((Process.clock_gettime(Process::CLOCK_MONOTONIC) - started_at) * 1000).round
      redacted = Redactor.redact_arguments(arguments).with_indifferent_access
      ToolCallLog.create!(
        connection: context.connection,
        user: context.user,
        tool_name: name_value,
        arguments_redacted: redacted,
        intent: redacted[:intent],
        sequence_id: redacted[:sequence_id],
        status: error_code ? :error : :ok,
        error_code:,
        duration_ms:,
        metadata: Redactor.redact_arguments(metadata)
      )

      response
    end

  end
end
