# frozen_string_literal: true

module AdminMcp
  module Tools
    class TriageQueue < BaseTool
      tool_name "triage_queue"
      description "List pending approvals, bank and internal transfers, and reimbursements in priority order."
      input_schema(properties: CONTEXT_PROPERTIES.merge(limit: { type: "integer", minimum: 1, maximum: 100 }))

      def self.call(server_context:, **arguments)
        execute_with_logging(server_context:, arguments:) do |context|
          limit = arguments.fetch(:limit, 10).clamp(1, 100)
          queue = context.connection.approval_batches.pending
                         .order(Arel.sql("CASE risk_level WHEN 'high' THEN 0 WHEN 'elevated' THEN 1 ELSE 2 END"), :created_at, :id)
                         .limit(limit).map do |batch|
            {
              record_type: "approval_batch", id: batch.id, status: batch.status, risk_level: batch.risk_level,
              url: "/admin/mcp/approvals/#{batch.id}",
            }
          end
          [AchTransfer.pending, Disbursement.pending.or(Disbursement.reviewing), Reimbursement::Report.pending].each do |relation|
            break if queue.size >= limit

            relation.find_each do |record|
              next unless Records.readable?(record, context:)

              queue << RecordSerializer.serialize_summary(record, context:)
              break if queue.size >= limit
            end
          end

          { records: queue, returned_count: queue.size }
        end
      end

    end
  end
end
