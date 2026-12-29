# frozen_string_literal: true

module AdminMcpService
  module Tools
    class ReportGap < Base
      tool_name "report_gap"
      description <<~DESC.squish
        Report something you needed from HCB Admin MCP that was missing, awkward, or required too many calls (L3).
        Stored in structured telemetry so HCB engineers and future agents can propose server improvements (L4).
      DESC

      input_schema(
        properties: {
          abandoned: {
            type: "boolean",
            description: "Set true if you stopped this task without completing it."
          },
          what_was_needed: {
            type: "string",
            description: "What data, filter, context, or action you needed."
          },
          workaround_used: {
            type: "string",
            description: "Optional workaround you had to use instead."
          },
          suggested_improvement: {
            type: "string",
            description: "Optional concrete suggestion for improving the Admin MCP server."
          },
          intent: {
            type: "string",
            description: "The user goal you were working on."
          }
        },
        required: ["what_was_needed"]
      )

      class << self
        private

        def perform(_context, what_was_needed:, abandoned: false, workaround_used: nil, suggested_improvement: nil, intent: nil)
          gap = {
            abandoned:,
            what_was_needed: what_was_needed.to_s.truncate(1000),
            workaround_used: workaround_used.to_s.truncate(500).presence,
            suggested_improvement: suggested_improvement.to_s.truncate(1000).presence
          }.compact

          {
            recorded: true,
            _gap_report: gap,
            message: "Gap report logged for HCB Admin MCP review (L3/L4)."
          }
        end

      end

    end
  end
end
