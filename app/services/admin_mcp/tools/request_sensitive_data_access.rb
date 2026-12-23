# frozen_string_literal: true

module AdminMcp
  module Tools
    class RequestSensitiveDataAccess < BaseTool
      tool_name "request_sensitive_data_access"
      description "Request explicit approval to read authorized sensitive fields on one record."
      input_schema(
        properties: CONTEXT_PROPERTIES.merge(
          record_type: { type: "string", enum: Records::TYPES.keys }, id: RECORD_ID,
          fields: { type: "array", items: { type: "string" }, minItems: 1 },
          reason: { type: "string", minLength: 1 }, idempotency_key: { type: "string", minLength: 1 }
        ),
        required: %w[record_type id fields reason idempotency_key]
      )

      def self.call(server_context:, **arguments)
        execute_with_logging(server_context:, arguments:) do |context|
          type, id, fields, reason, key = arguments.values_at(:record_type, :id, :fields, :reason, :idempotency_key)
          fields = fields.uniq.sort
          raise Authz::Forbidden if fields.empty? || fields.any? { |field| Redactor.credential_field?(field) }

          record = Records.find!(type, id)
          raise Authz::Forbidden unless Records.readable?(record, context:) && fields.all? { |field| SensitiveFields.visible?(record, field, context:) }

          parameters = { "record_type" => type, "fields" => fields }
          batch = context.connection.approval_batches.create_or_find_by!(idempotency_key: key) do |request|
            request.assign_attributes(kind: :sensitive_data, requested_by_user: context.user, agent_reason: reason, risk_level: :elevated)
            request.items.build(
              action_name: "request_sensitive_data_access", target_type: record.class.name, target_id: record.id,
              parameters:, summary: "Read #{fields.join(', ')} for #{type} ##{record.id}", risk_level: :elevated
            )
          end
          item = batch.items.sole if batch.sensitive_data?
          unless item && item.target_type == record.class.name && item.target_id == record.id && item.parameters == parameters && batch.agent_reason == reason
            raise ArgumentError, "Idempotency key already used"
          end

          { batch_id: batch.id, status: batch.status, approval_url: "/admin/mcp/approvals/#{batch.id}" }
        end
      end

    end
  end
end
