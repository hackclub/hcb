# frozen_string_literal: true

module AdminMcp
  module Tools
    # Runs a tool, logs the call (L1), and sends mistakes back as something the
    # agent can read and fix.
    class Base < MCP::Tool
      GOAL = {
        type: "string",
        description: "What your person is trying to get done, in a few words. Use the same words for every call towards it. HCB uses it to see where agents struggle."
      }.freeze

      class << self
        def call(server_context:, **arguments)
          connection = server_context[:connection]
          started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
          log = { tool: name_value, sql: arguments[:sql].to_s.truncate(20_000).presence, goal: arguments[:goal].to_s.squish.truncate(500).presence, mode: Access.new(connection).mode }

          begin
            body = perform(connection, log, **arguments.except(:goal))
            MCP::Tool::Response.new([{ type: "text", text: body.to_json }])
          rescue Error => e
            log[:error] = e.message
            MCP::Tool::Response.new([{ type: "text", text: e.message }], error: true)
          rescue => e
            log[:error] = "HCB broke: #{e.class}"
            Rails.error.report(e, handled: true, context: { admin_mcp_connection_id: connection.id })
            MCP::Tool::Response.new([{ type: "text", text: "Something went wrong in HCB, not in your request. It's been reported. Try it another way." }], error: true)
          ensure
            connection.calls.create!(**log, duration_ms: ((Process.clock_gettime(Process::CLOCK_MONOTONIC) - started) * 1000).round)
          end
        end

        private

        def perform(connection, log, **arguments) = raise(NotImplementedError)

      end

    end
  end
end
