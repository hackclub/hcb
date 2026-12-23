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
          *twins.map { |twin| { label: "Same amount between them", value: twin.name, url: urls.disbursement_url(twin), detail: "Number #{twin.id}, #{ApplicationController.helpers.time_ago_in_words(twin.created_at)} ago, #{twin.reviewing? ? "also waiting" : twin.aasm_state.humanize.downcase}", user_written: true } },
          { label: "Memo", value: transfer.name, user_written: true },
          { label: "Requested by", value: transfer.requested_by&.name || "HCB", detail: "#{ApplicationController.helpers.time_ago_in_words(transfer.created_at)} ago", user_written: true },
          { label: "Review page", value: "Open the transfer", url: review_url },
        ]
      end

      def risks
        @risks ||= [
          ("Large: over #{money(LARGE_CENTS)}" if transfer.amount > LARGE_CENTS),
          *worth_checking("transfer_reviews", "id = #{transfer.id}"),
          ("#{transfer.requested_by&.name} asked for this through an agent too" if Action.done.exists?(kind: "create_transfer", record_type: "Disbursement", record_id: transfer.id)),
        ].compact
      end

      def high_stakes? = risky_money?
      def money_cents = transfer.amount
      def organization_ids = [transfer.source_event_id, transfer.event_id]
      def related_records = [transfer, transfer.source_event, transfer.destination_event, transfer.local_hcb_code&.ledger_item].compact
      def record = transfer
      def state = { "state" => transfer.aasm_state, "amount" => money(transfer.amount), "from" => transfer.source_event.name, "to" => transfer.destination_event.name, "memo" => transfer.name }

      private

      def transfer = @transfer ||= find(Disbursement, :id, "transfer", table: "transfers")
      def twins = Disbursement.where(source_event_id: transfer.source_event_id, event_id: transfer.event_id, amount: transfer.amount, created_at: (transfer.created_at - 1.week)..(transfer.created_at + 1.week)).where.not(id: transfer.id).where.not(aasm_state: %w[rejected errored]).limit(3)
      def review_url = urls.disbursement_process_admin_url(transfer)
      def earlier = Disbursement.where(source_event_id: transfer.source_event_id, event_id: transfer.event_id).where.not(id: transfer.id).where.not(aasm_state: %w[rejected errored reviewing])

    end
  end
end
