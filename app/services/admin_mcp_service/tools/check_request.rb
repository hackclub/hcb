# frozen_string_literal: true

module AdminMcpService
  module Tools
    class CheckRequest < Base
      tool_name "check_request"
      description <<~DESC.squish
        Check the current status of a previously submitted approval request (pending, approved, completed,
        partially_failed, failed, rejected, canceled, undone), including per-step results, errors,
        revealed sensitive fields (once approved), and any rejection note from the human approver (A12).
      DESC

      input_schema(
        properties: {
          request_uid: {
            type: "string",
            description: "The request_uid (mcpr_...) returned by `run`."
          },
          intent: {
            type: "string",
            description: "Optional brief description of what you are trying to accomplish."
          }
        },
        required: ["request_uid"]
      )

      class << self
        private

        def perform(context, request_uid:, intent: nil)
          request = context.connection.requests.find_by(request_uid: request_uid.to_s)
          raise ActiveRecord::RecordNotFound unless request

          PlanExecutor.new(context:).serialize_request_response(request)
        end

      end

    end
  end
end
