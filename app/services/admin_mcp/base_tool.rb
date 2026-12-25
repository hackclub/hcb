# frozen_string_literal: true

module AdminMcp
  class BaseTool < MCP::Tool
    CONTEXT_PROPERTIES = { intent: { type: "string" }, sequence_id: { type: "string" } }.freeze
    RECORD_ID = { type: ["string", "integer"] }.freeze
    RUNTIME_MESSAGES = {
      "not_found"            => "The requested record was not found",
      "not_authorized"       => "This connection is not authorized for the request",
      "idempotency_conflict" => "This idempotency key was already used with different arguments",
      "query_timeout"        => "The query exceeded the time limit; narrow the query and try again",
      "invalid_argument"     => "The request did not meet the tool's argument requirements",
      "internal_error"       => "The tool could not complete the request",
    }.freeze

    def self.to_h
      super.tap { |definition| definition[:annotations] ||= {} }
    end

    def self.elapsed_ms(started_at)
      ((Process.clock_gettime(Process::CLOCK_MONOTONIC) - started_at) * 1000).round
    end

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
                     when ActionBatch::IdempotencyConflict then "idempotency_conflict"
                     when SqlReader::QueryTimeout then "query_timeout"
                     when ArgumentError, ActiveRecord::RecordInvalid then "invalid_argument"
                     else "internal_error"
                     end
        details = { error: error_code }
        details[:hint] = error.message if error.is_a?(SqlReader::InvalidQuery)
        details[:message] = error.message if error.is_a?(ActionRegistry::MissingTargetType)
        metadata[:validation_message] = details[:message] || details[:hint] || RUNTIME_MESSAGES.fetch(error_code)
        response = MCP::Tool::Response.new([{ type: "text", text: details.to_json }], error: true)
      end

      duration_ms = elapsed_ms(started_at)
      log_call(context:, arguments:, metadata:, error_code:, duration_ms:)
      response
    end

    def self.log_call(context:, arguments:, duration_ms:, error_code: nil, metadata: {})
      log_call_for(context:, tool_name: name_value, arguments:, duration_ms:, error_code:, metadata:)
    end

    def self.log_call_for(context:, tool_name:, arguments:, duration_ms:, error_code:, metadata: {}, operation: nil)
      redacted = Redactor.redact_arguments(arguments).with_indifferent_access
      operation = ActionBatch.canonical_request(operation || arguments.deep_stringify_keys.except("intent", "sequence_id"))
      fingerprint = OpenSSL::HMAC.hexdigest("SHA256", Rails.application.key_generator.generate_key("admin-mcp-argument-fingerprint"), operation.to_json)
      ToolCallLog.create!(
        connection: context.connection,
        user: context.user,
        tool_name:,
        arguments_redacted: redacted,
        intent: (redacted[:intent].presence if redacted[:intent].is_a?(String)) || inferred_intent(tool_name, redacted),
        sequence_id: (redacted[:sequence_id] if redacted[:sequence_id].is_a?(String)),
        status: error_code ? :error : :ok,
        error_code:,
        duration_ms:,
        metadata: Redactor.redact_arguments(metadata).merge(arguments_fingerprint: fingerprint)
      )

    end

    def self.inferred_intent(tool_name, arguments)
      case tool_name
      when "whoami" then "Check agent identity and permissions"
      when "request_actions"
        names = Array.wrap(arguments[:actions]).grep(Hash).filter_map { |action| action["action_name"] }
        actions = ActionRegistry.action_names & names
        actions.empty? ? "Request actions" : "Request actions: #{actions.join(', ')}"
      when "get_record", "list_records"
        type = arguments[:record_type]
        type = "record" unless Records::TYPES.key?(type)
        return "List #{type} records" if tool_name == "list_records"

        id = arguments[:id].to_s
        id.match?(/\A[0-9]{1,20}\z/) ? "Read #{type} ##{id}" : "Read #{type} details"
      when "query_sql" then "Run SQL query"
      else tool_name.humanize
      end
    end
    private_class_method :inferred_intent

  end
end
