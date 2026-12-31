# frozen_string_literal: true

class Payment
  class FailureReminderJob < ApplicationJob
    queue_as :low
    discard_on ActiveJob::DeserializationError

    def perform(attempt)
      payment = attempt.payment

      # Each failure schedules its own reminders, so an older attempt's are moot.
      return unless attempt.failed? && payment.attempts.first == attempt
      return unless payment.expires_at&.future?

      Payment::AttemptMailer.with(attempt:).failure_reminder.deliver_later
    end

  end

end
