# frozen_string_literal: true

module AdminMcp
  module Tools
    class TriageQueue < BaseTool
      tool_name "triage_queue"
      description "List pending approvals, transfers, reimbursements, applications and outstanding checks."
      input_schema(properties: CONTEXT_PROPERTIES.merge(limit: { type: "integer", minimum: 1, maximum: 100 }))

      def self.call(server_context:, **arguments)
        execute_with_logging(server_context:, arguments:) do |context|
          snapshot(context, limit: arguments.fetch(:limit, 10).clamp(1, 100))
        end
      end

      def self.snapshot(context, limit: 10)
        approvals = context.connection.approval_batches.pending
                           .order(Arel.sql("CASE risk_level WHEN 'high' THEN 0 WHEN 'elevated' THEN 1 ELSE 2 END"), :created_at, :id)
                           .limit(limit).each
        relations = [
          AchTransfer.pending, Disbursement.pending.or(Disbursement.reviewing), Reimbursement::Report.pending,
          Event::Application.submitted.or(Event::Application.under_review),
          Check.where(aasm_state: %w[scheduled pending approved in_transit in_transit_and_processed]),
        ]
        records = relations.map do |relation|
          relation.find_each.lazy.select { |record| Records.readable?(record, context:) }.to_enum
        end

        categories = [approvals, *records]
        queue = []
        while queue.size < limit && categories.any?
          categories = categories.select do |category|
            begin
              queue << queue_entry(category.next, context:)
              return { records: queue, returned_count: queue.size } if queue.size == limit

              true
            rescue StopIteration
              false
            end
          end
        end
        { records: queue, returned_count: queue.size }
      end

      def self.queue_entry(record, context:)
        return RecordSerializer.serialize_summary(record, context:) unless record.is_a?(ApprovalBatch)

        {
          record_type: "approval_batch", id: record.id, status: record.status, risk_level: record.risk_level,
          url: context.dashboard_url(Rails.application.routes.url_helpers.admin_mcp_approval_path(record)),
        }
      end

    end
  end
end
