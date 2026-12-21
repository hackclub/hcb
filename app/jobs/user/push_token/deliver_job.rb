# frozen_string_literal: true

class User
  class PushToken
    # Sends one notification to one device, so a retry never repeats it on the user's other devices.
    class DeliverJob < ApplicationJob
      queue_as :critical
      self.log_arguments = false

      retry_on Faraday::Error, wait: 10.seconds, attempts: 3 do |_job, error|
        Rails.error.report(error)
      end
      discard_on ActiveJob::DeserializationError # the device was removed

      # `user` is who the notification is for. The device may have changed hands since this was enqueued.
      def perform(push_token, user:, message:)
        return unless push_token.user == user && push_token.signed_in?

        ticket = ExpoPushService.send_message(message.merge(to: push_token.token))

        if ticket["status"] == "ok"
          CheckReceiptJob.set(wait: 15.minutes).perform_later(push_token, ticket_id: ticket["id"])
        else
          push_token.handle_delivery_error!(ticket)
        end
      end

    end

  end

end
