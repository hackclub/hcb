# frozen_string_literal: true

module AdminMcp
  module Tools
    class GetRequestStatus < BaseTool
      tool_name "get_request_status"
      description "Read the current status of one of your requests, including from a disconnected connection."
      input_schema(properties: CONTEXT_PROPERTIES.merge(batch_id: { type: "integer" }, idempotency_key: { type: "string" }))

      def self.call(server_context:, **arguments)
        execute_with_logging(server_context:, arguments:) do |context|
          lookup = arguments.slice(:batch_id, :idempotency_key)
          raise ArgumentError, "Provide either batch_id or idempotency_key" unless lookup.size == 1

          lookup[:id] = lookup.delete(:batch_id) if lookup.key?(:batch_id)
          owned = ApprovalBatch.where(requested_by_user_id: context.user.id)
          batch = owned.find_by(lookup.merge(connection_id: context.connection.id))
          unless batch
            raise ActiveRecord::RecordNotFound if context.connection.scoped_records.present? || context.connection.effective_pretend_not_admin?

            matches = owned.where(lookup).limit(2).to_a
            raise ArgumentError, "More than one request matches; provide batch_id" if matches.size > 1

            batch = matches.first || raise(ActiveRecord::RecordNotFound)
          end
          if context.connection.effective_pretend_not_admin? && !visible_while_pretending?(batch, context:)
            raise ActiveRecord::RecordNotFound
          end

          ActionBatch.payload(batch, context:)
        end
      end

      def self.visible_while_pretending?(batch, context:)
        return false unless batch.sensitive_data?

        batch.items.all? do |item|
          target = Records.find!(item.parameters.fetch("record_type"), item.target_id)
          item.target_type == target.class.name && Records.readable?(target, context:) &&
            item.parameters.fetch("fields").all? { |field| SensitiveFields.visible?(target, field, context:) }
        end
      end

    end
  end
end
