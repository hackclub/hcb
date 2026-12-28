# frozen_string_literal: true

module AdminMcp
  module Actions
    class RejectTransfer < ApproveTransfer
      writes :transfers, :update,
             about: "Reject a transfer that's waiting for staff. `note` is posted as a comment the team can see.",
             example: "UPDATE transfers SET state = 'rejected', note = 'Please add an invoice' WHERE id = 123",
             required: %w[id state],
             optional: %w[note],
             sets: { "state" => "rejected" }

      def authorize!(user) = authz(user).authorize!(transfer, to: :reject?)

      def atomic? = true

      def run!(by)
        transfer.mark_rejected!(by)
        if (note = text(:note))
          code = transfer.local_hcb_code
          (code.ledger_item || code).comments.create!(content: note, user: by, action: :rejected_transfer)
        end
        { result: { "id" => transfer.id, "state" => transfer.reload.aasm_state }, changes: { "state" => ["reviewing", transfer.aasm_state] } }
      end

      def sentence = "Reject #{money(transfer.amount)} from #{transfer.source_event.name} to #{transfer.destination_event.name}"
      def facts = [*super, ({ label: "Note the team will see, from you", value: text(:note), user_written: true } if text(:note))].compact
      def high_stakes? = false
      def risks = [*super, "It can't be brought back. The team would have to ask again"]

    end
  end
end
