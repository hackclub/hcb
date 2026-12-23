# frozen_string_literal: true

module AdminMcp
  module Tools
    class GetRequestStatus < BaseTool
      tool_name "get_request_status"
      description "Read the current status of a request owned by this connection."
      input_schema(properties: CONTEXT_PROPERTIES.merge(batch_id: { type: "integer" }, idempotency_key: { type: "string" }))

      def self.call(server_context:, **arguments)
        execute_with_logging(server_context:, arguments:) do |context|
          lookup = arguments.slice(:batch_id, :idempotency_key)
          raise ArgumentError, "Provide either batch_id or idempotency_key" unless lookup.size == 1

          lookup[:id] = lookup.delete(:batch_id) if lookup.key?(:batch_id)
          ActionBatch.payload(context.connection.approval_batches.find_by!(lookup), context:)
        end
      end

    end
  end
end
