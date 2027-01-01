# frozen_string_literal: true

module Api
  module V5
    module Mcp
      module Tools
        class Search < Base
          tool_name "hcb_api_search"
          title "Find HCB operations"
          description "Finds HCB operations by what they do, like \"list transactions\" or \"send a check\". Only returns ones this connection may use."
          input_schema(
            properties: {
              query: { type: "string", minLength: 1, maxLength: 200, description: "What you want to do, in a few words." },
              limit: { type: "integer", minimum: 1, maximum: 25, description: "How many to return. 10 unless you say otherwise." }
            },
            required: ["query"]
          )
          annotations(read_only_hint: true, destructive_hint: false, idempotent_hint: true, open_world_hint: false)

          def self.perform(dispatcher, context, query:, limit: 10)
            dispatcher.charge(:mcp_meta)
            operations = SearchIndex.search(query, limit:, scopes: context.api.method(:scope?))

            dispatcher.result({ operations: operations.map { |operation|
              { operation_id: operation.id, summary: operation.summary, tool: operation.get? ? "hcb_api_read" : "hcb_api_write", confirmation: confirmation(operation) }
            } }.as_json)
          end
          private_class_method :perform

        end
      end
    end
  end
end
