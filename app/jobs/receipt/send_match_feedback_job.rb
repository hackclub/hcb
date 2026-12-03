# frozen_string_literal: true

class Receipt
  # Sends what a person did with a receipt-matching suggestion to Coolhand as feedback on the LLM request it
  # concerns (see ReceiptService::MatchFeedback). It's fire and forget: a send that fails costs a data point, never
  # anything a user sees, so it isn't retried. It is reported, though: Coolhand's own logging is muted outside
  # development (config.silent), so a run of these reports is the only sign that feedback has stopped arriving.
  class SendMatchFeedbackJob < ApplicationJob
    queue_as :low

    def perform(attributes)
      return unless Coolhand.configuration.enabled && Coolhand.configuration.api_key.present?

      Coolhand.feedback_service.create_feedback(attributes.symbolize_keys, raise_on_error: true)
    rescue Coolhand::Error => e
      Rails.error.report(e, handled: true, context: { client_unique_id: attributes["client_unique_id"] })
    end

  end

end
