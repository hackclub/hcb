# frozen_string_literal: true

module AdminMcp
  module Tools
    class TriageQueue < BaseTool
      tool_name "triage_queue"
      description "List pending approvals, transfers, reimbursements, applications, outstanding checks and missing receipts."
      input_schema(properties: CONTEXT_PROPERTIES.merge(limit: { type: "integer", minimum: 1, maximum: 100 }))

      def self.call(server_context:, **arguments)
        execute_with_logging(server_context:, arguments:) do |context|
          snapshot(context, limit: arguments.fetch(:limit, 10).clamp(1, 100))
        end
      end

      def self.snapshot(context, limit: 10)
        approvals = context.connection.approval_batches.pending
        category_counts = { approval_batch: approvals.count }
        candidates = {
          high_approval: approvals.high.order(:created_at, :id).limit(limit).to_a,
          elevated_approval: approvals.elevated.order(:created_at, :id).limit(limit).to_a,
          approval_batch: approvals.routine.order(:created_at, :id).limit(limit).to_a,
        }
        relations = {
          ach_transfer: AchTransfer.pending,
          disbursement: Disbursement.pending.or(Disbursement.reviewing),
          reimbursement_report: Reimbursement::Report.pending,
          event_application: Event::Application.submitted.or(Event::Application.under_review),
          check: Check.where(aasm_state: %w[scheduled pending approved in_transit in_transit_and_processed]),
          increase_check: IncreaseCheck.pending,
          wire: Wire.pending,
          paypal_transfer: PaypalTransfer.pending,
          check_deposit: CheckDeposit.manual_submission_required,
          wise_transfer: WiseTransfer.approved.where(sent_at: nil),
          missing_receipt: Ledger::Item.missing_receipt,
        }
        relations.each do |category, relation|
          rows = candidates[category] = []
          category_counts[category] = relation.find_each.count do |record|
            next false unless Records.readable?(record, context:)

            rows << record if rows.size < limit
            true
          end
        end

        urgent = candidates.delete(:high_approval) + candidates.delete(:elevated_approval)
        actionable = candidates.extract!(:disbursement, :check_deposit, :wise_transfer)
        queue = (urgent + interleave(actionable, limit) + interleave(candidates, limit))
                .first(limit).map { |record| queue_entry(record, context:) }
        total = category_counts.values.sum
        truncated = total > queue.size
        {
          records: queue, returned_count: queue.size, total_count: total, truncated:, category_counts:,
          how_to_get_rest: ("Increase triage_queue limit up to 100. For larger queues, page through list_records by record_type and pending status; use HCB Admin MCP settings for approval requests." if truncated),
        }
      end

      def self.interleave(candidates, limit)
        limit.times.flat_map { |index| candidates.values.filter_map { |rows| rows[index] } }
      end

      def self.queue_entry(record, context:)
        if record.is_a?(Ledger::Item)
          return RecordSerializer.ledger_summary(record, context:).merge(receipt_required: true, receipt_count: 0, _untrusted_content_fields: ["memo"])
        end

        return RecordSerializer.serialize_summary(record, context:) unless record.is_a?(ApprovalBatch)

        {
          record_type: "approval_batch", id: record.id, status: record.status, risk_level: record.risk_level,
          url: context.dashboard_url(Rails.application.routes.url_helpers.admin_mcp_approval_path(record)),
        }
      end

    end
  end
end
