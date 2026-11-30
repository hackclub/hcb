# frozen_string_literal: true

class Receipt
  # Sends what a person did with a receipt-matching suggestion to Coolhand as feedback on the LLM request it
  # concerns (see ReceiptMatch::Feedback). It's fire and forget: a send that fails costs a data point, never
  # anything a user sees, so it isn't retried. (Coolhand's client reports a failed send as nil rather than
  # raising, so there's nothing to rescue here either.)
  class SendMatchFeedbackJob < ApplicationJob
    queue_as :low

    def perform(attributes)
      return unless Coolhand.configuration.enabled && Coolhand.configuration.api_key.present?

      Coolhand.feedback_service.create_feedback(attributes.symbolize_keys)
    end

  end

end
