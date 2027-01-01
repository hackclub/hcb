# frozen_string_literal: true

class User
  class PushToken
    # Expo only learns after sending whether Apple or Google took a notification. This is how we find out that the app
    # was uninstalled, or that our push credentials stopped working.
    class CheckReceiptJob < ApplicationJob
      queue_as :low

      retry_on Faraday::Error, wait: 1.minute, attempts: 3 do |_job, error|
        Rails.error.report(error)
      end
      discard_on ActiveJob::DeserializationError # the device was removed

      def perform(push_token, ticket_id:)
        receipt = ExpoPushService.receipt(ticket_id)
        push_token.handle_delivery_error!(receipt) if receipt && receipt["status"] != "ok"
      end

    end

  end

end
