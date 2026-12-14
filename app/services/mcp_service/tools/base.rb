# frozen_string_literal: true

module McpService
  module Tools
    # Every HCB tool goes through here: it checks the token's scope, runs the
    # tool, and turns the errors a tool is expected to hit (not found, not
    # allowed, invalid input) into an MCP tool error the model can read and
    # act on, instead of a JSON-RPC internal error.
    class Base < MCP::Tool
      class << self
        def required_scope(value = nil)
          return @required_scope if value.nil?

          @required_scope = value
        end

        def call(server_context:, **arguments)
          context = server_context[:hcb]
          context.require_scope!(required_scope) if required_scope

          result = perform(context, **arguments)
          MCP::Tool::Response.new([{ type: "text", text: result.to_json }], structured_content: result)
        rescue ActiveRecord::RecordNotFound
          error_response("Not found. Check the ID and that you have access to it.")
        rescue Pundit::NotAuthorizedError
          error_response("You don't have permission to do that.")
        rescue ActiveRecord::RecordInvalid => e
          error_response(e.record.errors.full_messages.to_sentence)
        rescue InvalidArgument => e
          error_response(e.message)
        end

        private

        def perform(context, **arguments)
          raise NotImplementedError
        end

        def error_response(message)
          MCP::Tool::Response.new([{ type: "text", text: message }], error: true)
        end

        def find_organization!(id)
          Event.find_by_public_id(id) || Event.find_by!(slug: id)
        end

        def find_transaction!(id)
          HcbCode.find_by_public_id!(id)
        end

        def serialize_transactions(items)
          items.map { |item| Serializer.transaction(item) }
        end

      end

    end
  end
end
