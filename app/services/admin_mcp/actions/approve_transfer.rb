# frozen_string_literal: true

module AdminMcp
  module Actions
    class ApproveTransfer < Base
      writes :transfers, :update,
             about: "Approve a transfer that's waiting for staff.",
             example: "UPDATE transfers SET state = 'approved' WHERE id = 123",
             required: %w[id state],
             sets: { "state" => "approved" }

      def authorize!(user) = authz(user).authorize!(transfer, to: :approve?)

      def check!
        raise Error, "Transfer #{transfer.id} is #{transfer.aasm_state}, so there's nothing to decide." unless transfer.reviewing?
        raise Error, "Transfer #{transfer.id} is one part of a split repayment, which is decided as a whole at #{review_url}." if transfer.repayment_split
      end

      # HCB keeps a record of approvals it refused for being over someone's limit,
      # which rolling back would lose.
      def atomic? = false

      def run!(by)
        transfer.approve_by_admin(by)
        { result: { "id" => transfer.id, "state" => transfer.reload.aasm_state }, changes: { "state" => ["reviewing", transfer.aasm_state] } }
      end

      def sentence = "Approve #{money(transfer.amount)} from #{transfer.source_event.name} to #{transfer.destination_event.name}"

      def facts
        source, destination = transfer.source_event, transfer.destination_event
        [
          { label: "Amount", value: money(transfer.amount) },
          organization_fact("From", source),
          { label: "It has", value: money(source.balance_available_v2_cents), detail: "With this already set aside" },
          organization_fact("To", destination),
          { label: "Between them before", value: earlier.any? ? "#{earlier.count} #{"transfer".pluralize(earlier.count)} this way, #{money(earlier.sum(:amount))} in all" : "Nothing" },
          { label: "Memo", value: transfer.name, user_written: true },
          { label: "Requested by", value: transfer.requested_by&.name || "HCB", detail: "#{ApplicationController.helpers.time_ago_in_words(transfer.created_at)} ago", user_written: true },
          { label: "Review page", value: "Open the transfer", url: review_url },
        ]
      end

      def risks
        [
          ("Large: over #{money(CreateTransfer::LARGE_CENTS)}" if transfer.amount > CreateTransfer::LARGE_CENTS),
          ("These organizations have never transferred money to each other" if earlier.none?),
          ("#{transfer.source_event.name}'s balance is below zero" if transfer.source_event.balance_available_v2_cents.negative?),
          ("The same amount went between them in the last week. Is this a duplicate?" if earlier.where(amount: transfer.amount, created_at: 1.week.ago..).any?),
          ("One of the organizations is frozen" if transfer.source_event.financially_frozen? || transfer.destination_event.financially_frozen?),
          ("#{transfer.requested_by&.name} asked for this through an agent too" if Action.done.exists?(kind: "create_transfer", record_type: "Disbursement", record_id: transfer.id)),
        ].compact
      end

      def money_cents = transfer.amount
      def organization_ids = [transfer.source_event_id, transfer.event_id]
      def related_records = [transfer, transfer.source_event, transfer.destination_event, transfer.local_hcb_code&.ledger_item].compact
      def record = transfer
      def state = { "state" => transfer.aasm_state, "amount" => money(transfer.amount), "from" => transfer.source_event.name, "to" => transfer.destination_event.name, "memo" => transfer.name }

      private

      def transfer = @transfer ||= find(Disbursement, :id, "transfer", table: "transfers")
      def review_url = urls.disbursement_process_admin_url(transfer)
      def earlier = Disbursement.where(source_event_id: transfer.source_event_id, event_id: transfer.event_id).where.not(id: transfer.id).where.not(aasm_state: %w[rejected errored reviewing])

    end
  end
end
