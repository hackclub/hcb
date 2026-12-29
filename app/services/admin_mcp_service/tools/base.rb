# frozen_string_literal: true

module AdminMcpService
  module Tools
    class Base < MCP::Tool
      class << self
        def call(server_context:, **arguments)
          context = server_context[:admin_mcp]
          intent = arguments[:intent] || arguments["intent"] || arguments[:reason] || arguments["reason"]
          ops = extract_operations(arguments)

          result = Telemetry.instrument(
            context:,
            tool_name: name_value,
            arguments:,
            intent:,
            operations: ops
          ) do
            perform(context, **arguments)
          end

          MCP::Tool::Response.new([{ type: "text", text: result.to_json }], structured_content: result)
        rescue Errors::BaseError => e
          error_response(e.message, code: e.code)
        rescue Authz::NotAuthorized => e
          error_response("Not authorized: #{e.message}", code: "not_authorized")
        rescue ActiveRecord::RecordNotFound
          error_response("Record not found or outside your current permissions.", code: "not_found")
        rescue ActiveRecord::RecordInvalid, ActiveRecord::RecordNotSaved => e
          error_response(e.record&.errors&.full_messages&.to_sentence.presence || e.message, code: "validation_error")
        end

        private

        def perform(_context, **_arguments)
          raise NotImplementedError
        end

        def extract_operations(arguments)
          steps = arguments[:steps] || arguments["steps"]
          if steps.is_a?(Array)
            return steps.map do |s|
              next unless s.is_a?(Hash)

              op = s[:op] || s["op"]
              target = s[:resource] || s["resource"] || s[:action] || s["action"]
              [op, target].compact.join(":")
            end.compact
          end

          if name_value == "discover"
            target = arguments[:resource] || arguments["resource"] || arguments[:section] || arguments["section"] || "overview"
            return ["discover:#{target}"]
          end

          []
        end

        def error_response(message, code: "error")
          payload = { error: code, message: }
          MCP::Tool::Response.new([{ type: "text", text: payload.to_json }], error: true)
        end

      end

    end
  end
end
