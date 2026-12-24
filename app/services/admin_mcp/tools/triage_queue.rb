# frozen_string_literal: true

module AdminMcp
  module Tools
    class TriageQueue < BaseTool
      tool_name "triage_queue"
      AGE_CENTS_PER_HOUR = 100
      description "List pending approvals, transfers, reimbursements, applications, outstanding checks and missing receipts."
      input_schema(properties: CONTEXT_PROPERTIES.merge(limit: { type: "integer", minimum: 1, maximum: 100 }))

      def self.call(server_context:, **arguments)
        execute_with_logging(server_context:, arguments:) do |context|
          snapshot(context, limit: arguments.fetch(:limit, 10).clamp(1, 100))
        end
      end

      def self.snapshot(context, limit: 10)
        approvals = context.connection.approval_batches.pending
        urgent = approvals.where(risk_level: %w[high elevated]).to_a
        if context.staff_write? && context.connection.scoped_records.blank?
          other = ApprovalBatch.pending.action.where(risk_level: %w[high elevated]).where.not(connection: context.connection)
          urgent.concat(other.includes(:connection, :items).select { |batch| ActionBatch.can_review?(batch, context.effective_user, all: false) })
        end
        urgent.sort_by! { |batch| [batch.high? ? 0 : 1, batch.created_at, batch.id] }
        category_counts = { approval_batch: approvals.routine.count + urgent.size }
        now = Time.current
        candidates = approvals.routine.order(:created_at, :id).limit(limit).map do |batch|
          [urgency(batch, category: :approval_batch, now:), batch]
        end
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
          category_counts[category] = relation.find_each.count do |record|
            next false unless Records.readable?(record, context:)

            rank = urgency(record, category:, now:)
            position = candidates.bsearch_index { |entry| (entry.first <=> rank).positive? } || candidates.size
            if position < limit
              candidates.insert(position, [rank, record])
              candidates.pop if candidates.size > limit
            end
            true
          end
        end

        queue = (urgent + candidates.map(&:last))
                .first(limit).map { |record| queue_entry(record, context:) }
        total = category_counts.values.sum
        truncated = total > queue.size
        {
          records: queue, returned_count: queue.size, total_count: total, truncated:, category_counts:,
          how_to_get_rest: ("Increase triage_queue limit up to 100. For larger queues, page through list_records by record_type and pending status; use HCB Admin MCP settings for approval requests." if truncated),
        }
      end

      def self.urgency(record, category:, now:)
        amount = record.try(:usd_amount_cents_or_quoted) || record.try(:amount_cents) || record.try(:amount)
        since = (category == :missing_receipt ? record.receipt_due_at : record.created_at) || record.created_at
        age_hours = [(now - since.to_time) / 1.hour, 0].max
        score = amount.to_i.abs + age_hours * AGE_CENTS_PER_HOUR
        [-score, since.to_time, category.to_s, record.id]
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
