# frozen_string_literal: true

module Api
  module V5
    module Mcp
      module Tools
        class Details < Base
          tool_name "hcb_api_details"
          title "See how to call an HCB operation"
          description "Shows an operation's parameters, body, response, errors and an example. Read it before you call an operation for the first time."
          input_schema(properties: { operation_id: { type: "string", description: "From hcb_api_search, like tags.list." } }, required: ["operation_id"])
          annotations(read_only_hint: true, destructive_hint: false, idempotent_hint: true, open_world_hint: false)

          def self.perform(dispatcher, _context, operation_id:)
            dispatcher.charge(:mcp_meta)
            operation = OperationRegistry.find(operation_id)
            return dispatcher.failure("unknown_operation", "There's no operation #{operation_id.truncate(80)}. Find one with hcb_api_search.") if operation.nil?
            return dispatcher.result({ operation_id:, summary: operation.summary, available: false, reason: operation.mcp_reason }.as_json) unless operation.mcp?

            documentation = operation.documentation
            dispatcher.result({
              operation_id:, summary: operation.summary, description: operation.description, tool: operation.get? ? "hcb_api_read" : "hcb_api_write",
              method: operation.method, path: operation.path_template, scope: operation.scope, confirmation: confirmation(operation),
              parameters: Openapi::Loader.parameters(operation).map { |parameter| parameter.except("x-hcb-expand") },
              body: Openapi::Loader.request_schema(operation), response: Openapi::Loader.response_schema(operation),
              errors: documentation["errors"], example: documentation["example"]
            }.compact.as_json)
          end
          private_class_method :perform

        end
      end
    end
  end
end
