# frozen_string_literal: true

module AdminMcp
  module Tools
    class ProposeServerImprovement < BaseTool
      tool_name "propose_server_improvement"
      description "Submit a proposal for human review in HCB. Reviewing it never changes the server."
      input_schema(
        properties: CONTEXT_PROPERTIES.merge(
          title: { type: "string", minLength: 1, maxLength: 200 },
          evidence_log_ids: { type: "array", minItems: 1, maxItems: 25, items: { type: "integer" } },
          proposed_change: { type: "string", minLength: 1, maxLength: 5000 },
          reason: { type: "string", minLength: 1, maxLength: 5000 },
          idempotency_key: { type: "string", minLength: 1, maxLength: 255 }
        ),
        required: %w[title evidence_log_ids proposed_change reason idempotency_key]
      )

      def self.call(server_context:, **arguments)
        execute_with_logging(server_context:, arguments:) do |context|
          raise Authz::Forbidden unless context.staff_read?

          title, ids, change, reason, key = arguments.values_at(:title, :evidence_log_ids, :proposed_change, :reason, :idempotency_key)
          ids = ids.uniq.sort
          raise ArgumentError if title.blank? || change.blank? || reason.blank?

          evidence = context.connection.tool_call_logs.where(id: ids)
          raise ActiveRecord::RecordNotFound unless ids.present? && evidence.count == ids.size

          parameters = { "title" => title, "evidence_log_ids" => ids, "proposed_change" => change }
          batch = context.connection.with_lock do
            raise Authz::Forbidden if context.connection.revoked_at?

            context.connection.approval_batches.create_or_find_by!(idempotency_key: key) do |request|
              request.assign_attributes(kind: :server_improvement, requested_by_user: context.user, agent_reason: reason)
              request.items.build(action_name: tool_name, parameters:, summary: "Review server improvement proposal")
            end
          end
          unless batch.server_improvement? && batch.items.sole.parameters == parameters && batch.agent_reason == reason
            raise ArgumentError, "Idempotency key already used"
          end

          ActionBatch.payload(batch, context:).merge(_untrusted_content_fields: %w[title proposed_change reason]) do |_key, fields, additional|
            fields | additional
          end
        end
      end

    end
  end
end
