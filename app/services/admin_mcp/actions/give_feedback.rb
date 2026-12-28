# frozen_string_literal: true

module AdminMcp
  module Actions
    class GiveFeedback < Base
      writes :feedback, :insert,
             about: "Tell the people who build this what you needed and couldn't get.",
             example: "INSERT INTO feedback (needed, tried, suggestion) VALUES ('When a check was cashed', 'checks.bank_status has no date', 'Add checks.cashed_at')",
             required: %w[needed],
             optional: %w[tried suggestion],
             approval: "never needed"

      def authorize!(_user) = true
      def check! = text(:needed, required: true)
      def internal_and_reversible? = true

      def run!(_by)
        feedback = Feedback.create!(connection:, needed: text(:needed), tried: text(:tried), suggestion: text(:suggestion))
        { result: { "id" => feedback.id } }
      end

      def sentence = "Send feedback"

    end
  end
end
