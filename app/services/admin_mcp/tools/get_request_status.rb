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
        target = ActionRegistry.resolve_target(item.action_name, item.target_type, item.target_id) if item.target_id
        return false if !target && (!context.staff_read? || context.connection.scoped_records.present?)

        parameters = ActionBatch.requested_parameters(item)
        records = ActionRegistry.related_records(item.action_name, parameters.except(*references.keys))
        records << target if target
        if item.result["target_id"] && item.result.values_at("target_type", "target_id") != [item.target_type, item.target_id]
          records << item.result.fetch("target_type").constantize.find(item.result.fetch("target_id"))
        end
        records.all? { |record| action_record_readable?(record, context:) }
      rescue ArgumentError, KeyError
        false
      end

      def self.action_record_readable?(record, context:)
        subject = ActionRegistry.scope_record(record.is_a?(Comment) ? record.commentable : record)
        return false unless subject && context.record_in_scope?(subject)
        return false if record.is_a?(Disbursement) && ![record.source_event, record.event].all? { |event| Records.readable?(event, context:) }

        if subject == record
          Records.readable?(record, context:)
        else
          context.authz.allowed_to?(:show?, record) && Records.readable?(subject, context:)
        end
      rescue ActionPolicy::NotFound, ActionPolicy::UnknownRule
        context.staff_read? && context.connection.scoped_records.blank?
      end

    end
  end
end
