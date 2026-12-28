# frozen_string_literal: true

module AdminMcp
  module Actions
    class CancelRequest < Base
      writes :requests, :update,
             about: "Take back one of your own requests while it's still waiting.",
             example: "UPDATE requests SET status = 'canceled' WHERE id = 12",
             required: %w[id status],
             sets: { "status" => "canceled" },
             approval: "never needed: it only stops something"

      def authorize!(user) = user.id == target.connection.user_id && target.connection_id == connection.id || raise(Authz::Forbidden)
      def check! = target.waiting? || raise(Error, "Request #{target.id} is #{target.status}, so it can't be canceled.")
      def internal_and_reversible? = true

      def run!(_by)
        target.cancel!("Canceled by the agent")
        { result: { "id" => target.id }, changes: { "status" => %w[waiting canceled] } }
      end

      def sentence = "Cancel request ##{target.id}"

      private

      def target = @target ||= find(Submission, :id, "request", table: "requests")

    end
  end
end
