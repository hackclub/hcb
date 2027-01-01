# frozen_string_literal: true

module Api
  module V5
    module Mcp
      module Tools
        class Read < Base
          tool_name "hcb_api_read"
          title "Read from HCB"
          description "Runs an HCB operation that only reads. Lists return 10 items unless you set query.limit; pass next_cursor as query.after for more."
          input_schema(
            properties: {
              operation_id: { type: "string", description: "From hcb_api_search, like tags.list." },
              path_params: { type: "object", description: "Values for the path, like {\"id\": \"tag_x8Hk2\"}." },
              query: { type: "object", description: "Query parameters." },
              fields: { type: "array", items: { type: "string" }, description: "Only return these fields of each object." }
            },
            required: ["operation_id"]
          )
          annotations(read_only_hint: true, destructive_hint: false, idempotent_hint: true, open_world_hint: false)

          def self.perform(dispatcher, _context, operation_id:, path_params: nil, query: nil, fields: nil)
            operation = OperationRegistry.find(operation_id)
            return dispatcher.failure("wrong_tool", "#{operation_id} changes something. Use hcb_api_write.") if operation && !operation.get?

            dispatcher.call(operation_id, path_params: hash(path_params), query: hash(query), fields:)
          end
          private_class_method :perform

        end
      end
    end
  end
end
