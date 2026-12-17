# frozen_string_literal: true

module AdminMcpService
  module Tools
    # Base class for all Admin MCP tools. Enforces AdminMcpService::Context auth,
    # logs every call (success or error) to admin_mcp_audit_logs, and turns
    # expected errors into readable MCP tool errors.
    class Base < MCP::Tool
      class << self
        def required_scope
          AdminMcpController::READ_SCOPE
        end

        def call(server_context:, **arguments)
          context = server_context[:admin_hcb]
          started_at = Process.clock_gettime(Process::CLOCK_MONOTONIC)

          context.authorize!(required_scope)
          result = perform(context, **arguments)
          text, structured, audit_meta = format_result(result)

          record_audit(context, arguments:, started_at:, status: "ok", byte_size: text.bytesize, **audit_meta)
          MCP::Tool::Response.new([{ type: "text", text: }], structured_content: structured)
        rescue Authz::NotAuthorized => e
          record_audit(context, arguments:, started_at:, status: "error", error_message: e.message)
          error_response("You don't have permission to do that.")
        rescue InvalidArgument => e
          record_audit(context, arguments:, started_at:, status: "error", error_message: e.message)
          error_response(e.message)
        end

        private

        def perform(context, **arguments)
          raise NotImplementedError
        end

        def format_result(result)
          text = result.to_json
          [text, result, { row_count: result[:row_count] }]
        end

        def error_response(message)
          MCP::Tool::Response.new([{ type: "text", text: message }], error: true)
        end

        def record_audit(context, arguments:, started_at:, status:, row_count: nil, byte_size: nil, error_message: nil)
          return unless context&.user

          duration_ms = ((Process.clock_gettime(Process::CLOCK_MONOTONIC) - started_at) * 1000).round
          statement = arguments[:query].presence
          logged_args = arguments.except(:query).transform_values { |v| v.is_a?(String) ? v.truncate(200) : v }

          Rails.error.handle do
            AdminMcpAuditLog.create!(
              user: context.user,
              api_token: context.token,
              tool_name: name_value,
              statement: statement&.truncate(10_000),
              arguments: logged_args,
              row_count:,
              byte_size:,
              duration_ms:,
              status:,
              error_message: error_message&.truncate(1_000)
            )
          end
        end

      end

    end
  end
end
