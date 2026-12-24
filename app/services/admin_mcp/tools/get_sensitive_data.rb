# frozen_string_literal: true

module AdminMcp
  module Tools
    class GetSensitiveData < BaseTool
      tool_name "get_sensitive_data"
      description "Read sensitive fields approved for this connection and record the access."
      input_schema(properties: CONTEXT_PROPERTIES.merge(batch_id: { type: "integer" }), required: ["batch_id"])

      def self.call(server_context:, **arguments)
        execute_with_logging(server_context:, arguments:) do |context|
          batch = context.connection.approval_batches.sensitive_data.find(arguments.fetch(:batch_id))
          raise Authz::Forbidden unless batch.approved? && batch.approved_by_user_id == context.user.id

          item = batch.items.sole
          record = Records.find!(item.parameters.fetch("record_type"), item.target_id)
          fields = item.parameters.fetch("fields")
          unless item.target_type == record.class.name && Records.readable?(record, context:) &&
                 fields.all? { |field| !Redactor.credential_field?(field) && SensitiveFields.visible?(record, field, context:) }
            raise Authz::Forbidden
          end

          values = fields.index_with { |field| SensitiveFields.value(record, field) }
          AuditLog.create!(
            connection: context.connection, user: context.user, approved_by_user: batch.approved_by_user,
            approval_item: item, action_name: "get_sensitive_data", target_type: item.target_type, target_id: item.target_id,
            needed_approval: true, agent_reason: batch.agent_reason, metadata: { fields: }
          )
          untrusted_fields = values.filter_map do |field, value|
            field if value.present? && SensitiveFields::USER_SUPPLIED_FIELDS.include?(field)
          end
          { batch_id: batch.id, id: record.id, record_type: item.parameters.fetch("record_type"), fields: values, _untrusted_content_fields: untrusted_fields }
        end
      end

    end
  end
end
