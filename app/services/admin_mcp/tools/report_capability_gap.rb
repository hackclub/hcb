# frozen_string_literal: true

module AdminMcp
  module Tools
    class ReportCapabilityGap < BaseTool
      tool_name "report_capability_gap"
      description "Report an HCB capability that would help you complete your goal."
      input_schema(
        properties: CONTEXT_PROPERTIES.merge(
          goal: { type: "string", minLength: 1 }, missing_capability: { type: "string", minLength: 1 },
          workaround_attempted: { type: "string" }
        ),
        required: %w[goal missing_capability]
      )

      def self.call(server_context:, **arguments)
        metadata = arguments.slice(:goal, :missing_capability, :workaround_attempted).merge(capability_gap: true)
        execute_with_logging(server_context:, arguments:, metadata:) { { recorded: true } }
      end

    end
  end
end
