# frozen_string_literal: true

module AdminMcp
  module Actions
    class RejectCheck < RejectAch
      writes :checks, :update,
             about: "Reject a check that's waiting for staff. To approve one, open its review_url.",
             example: "UPDATE checks SET state = 'rejected' WHERE id = 123",
             required: %w[id state],
             optional: %w[note],
             sets: { "state" => "rejected" }

      private

      def payment = @payment ||= find(IncreaseCheck, :id, "check", table: "checks")
      def review_url = urls.increase_check_process_admin_url(payment)

    end
  end
end
