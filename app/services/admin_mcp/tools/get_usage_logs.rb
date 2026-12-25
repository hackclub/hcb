# frozen_string_literal: true

module AdminMcp
  module Tools
    class GetUsageLogs < BaseTool
      tool_name "get_usage_logs"
      description "Read recent redacted usage on this connection and summarize friction."
      input_schema(properties: CONTEXT_PROPERTIES.merge(limit: { type: "integer", minimum: 1, maximum: 100 }))
      annotations(read_only_hint: true, destructive_hint: false, open_world_hint: false)

      def self.call(server_context:, **arguments)
        execute_with_logging(server_context:, arguments:) do |context|
          raise Authz::Forbidden unless context.staff_read?

          recent = FrictionAnalyzer.recent(context.connection.tool_call_logs).to_a
          calls = recent.first(arguments.fetch(:limit, 50))
          {
            calls: calls.map do |call|
              call.as_json(only: %i[id tool_name status error_code duration_ms created_at sequence_id intent arguments_redacted])
                  .merge("validation_message" => call.metadata["validation_message"])
            end,
            friction: FrictionAnalyzer.analyze(recent),
            capability_gaps: calls.filter_map { |call| FrictionAnalyzer.capability_gap(call) },
            _untrusted_content_fields: FrictionAnalyzer::UNTRUSTED_FIELDS | %w[sequence_id validation_message],
          }
        end
      end

    end
  end
end
