# frozen_string_literal: true

module AdminMcp
  module Actions
    # Approving an ACH, check, wire, PayPal or Wise payment stays on its review
    # page for now: each has steps there (tax classification, realtime, quotes)
    # that a yes here would skip.
    class RejectAch < Base
      writes :ach_transfers, :update,
             about: "Reject an ACH transfer that's waiting for staff. To approve one, open its review_url.",
             example: "UPDATE ach_transfers SET state = 'rejected', note = 'The name doesn''t match the account' WHERE id = 123",
             required: %w[id state],
             optional: %w[note],
             sets: { "state" => "rejected" }

      def authorize!(user) = authz(user).authorize!(payment, to: :reject?)
      def check! = payment.pending? || raise(Error, "Payment #{payment.id} is #{payment.aasm_state}, so there's nothing to reject.")

      def run!(by)
        payment.mark_rejected!(by)
        payment.ledger_item.comments.create!(content: text(:note), user: by, action: :rejected_transfer) if text(:note) && payment.ledger_item
        { result: { "id" => payment.id, "state" => payment.reload.aasm_state }, changes: { "state" => ["pending", payment.aasm_state] } }
      end

      def sentence = "Reject #{money(payment.amount)} from #{payment.event.name} to #{payment.recipient_name}"

      def facts
        [
          { label: "Amount", value: money(payment.amount) },
          organization_fact("From", payment.event),
          balance_fact(checks),
          { label: "To", value: payment.recipient_name, user_written: true },
          { label: "For", value: payment.payment_for, user_written: true },
          { label: "Review page", value: "Payment #{payment.id}", url: review_url },
          ({ label: "Note the team will see, from you", value: text(:note), user_written: true } if text(:note)),
        ].compact
      end

      def risks = [*checks["worth_checking"], "It can't be brought back. The team would have to ask again"]
      def money_cents = payment.amount
      def organization_ids = [payment.event_id]
      def related_records = [payment, payment.event, payment.ledger_item].compact
      def record = payment
      def state = { "state" => payment.aasm_state, "amount" => money(payment.amount), "recipient" => payment.recipient_name }

      private

      def checks = review("payment_reviews", "method = '#{self.class.table}' AND payment_id = #{payment.id}")
      def payment = @payment ||= find(AchTransfer, :id, "ACH transfer", table: "ach_transfers")
      def review_url = urls.ach_start_approval_admin_url(payment)

    end
  end
end
