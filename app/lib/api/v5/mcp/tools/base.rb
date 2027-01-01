# frozen_string_literal: true

module Api
  module V5
    module Mcp
      module Tools
        class Base < ::MCP::Tool
          class << self
            def call(server_context:, **arguments)
              context = server_context[:hcb]

              perform(Dispatcher.new(context, tool: name_value), context, **arguments)
            rescue Api::V5::Error => e
              ::MCP::Tool::Response.new([{ type: "text", text: e.to_json }], error: true, structured_content: e.as_json)
            end

            private

            # A model sends plain hashes, sometimes with null for "nothing"
            def hash(value) = (value || {}).to_h

            def confirmation(operation) = operation.confirmed? ? "required" : "none"

          end

        end
      end
    end
  end
end
