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
          raise ActiveRecord::RecordNotFound unless visible?(batch, context:)

          ActionBatch.payload(batch, context:)
        end
      end

      def self.visible?(batch, context:)
        if batch.sensitive_data?
          return batch.items.all? do |item|
            target = Records.find!(item.parameters.fetch("record_type"), item.target_id)
            next false unless item.target_type == target.class.name && Records.readable?(target, context:)

            item.parameters.fetch("fields").all? { |field| SensitiveFields.visible?(target, field, context:) }
          end
        end

        return false if context.connection.effective_pretend_not_admin?
        return context.staff_read? if batch.server_improvement?

        batch.items.all? { |item| action_item_visible?(item, context:) }
      end

      def self.action_item_visible?(item, context:)
        references = item.parameters.fetch("step_references", {})
        if item.target_id
          target = resolve_target(item)
          return false unless (target && ActionStatusVisibility.readable?(target, context:)) ||
                              ActionStatusVisibility.retain?(item.parameters[ActionStatusVisibility::HISTORY_KEY], item, context:)
        elsif !context.staff_read? || context.connection.scoped_records.present?
          return false
        end

        parameters = ActionBatch.requested_parameters(item)
        records = ActionRegistry.related_records(item.action_name, parameters.except(*references.keys))
        if item.result["target_id"] && item.result.values_at("target_type", "target_id") != [item.target_type, item.target_id]
          records << item.result.fetch("target_type").constantize.find(item.result.fetch("target_id"))
        end
        records.all? { |record| ActionStatusVisibility.readable?(record, context:) }
      rescue ArgumentError, KeyError
        false
      end

      def self.resolve_target(item)
        ActionRegistry.resolve_target(item.action_name, item.target_type, item.target_id)
      rescue ActiveRecord::RecordNotFound
        nil
      end

    end
  end
end
