# frozen_string_literal: true

module Api
  module V5
    module Mcp
      module Tools
        class Write < Base
          tool_name "hcb_api_write"
          title "Change something in HCB"
          description <<~TEXT.squish
            Runs an HCB operation that changes something. Some need the user's approval first: those answer confirmation_required with a link.
            Give the user the link, and once they've approved, send exactly the same request again with the confirmation_id.
          TEXT
          input_schema(
            properties: {
              operation_id: { type: "string", description: "From hcb_api_search, like tags.create." },
              path_params: { type: "object", description: "Values for the path, like {\"id\": \"tag_x8Hk2\"}." },
              body: { type: "object", description: "The request body." },
              confirmation_id: { type: "string", description: "The ID of the approval the user gave, when one was needed." }
            },
            required: ["operation_id"]
          )
          annotations(read_only_hint: false, destructive_hint: true, idempotent_hint: false, open_world_hint: true)

          def self.perform(dispatcher, _context, operation_id:, path_params: nil, body: nil, confirmation_id: nil)
            operation = OperationRegistry.find(operation_id)
            return dispatcher.failure("wrong_tool", "#{operation_id} only reads. Use hcb_api_read.") if operation&.get?

            dispatcher.call(operation_id, path_params: hash(path_params), body: hash(body), confirmation_id:)
          end
          private_class_method :perform

        end
      end
    end
  end
end
