# frozen_string_literal: true

class Payment
  class AttemptMailerPreview < ActionMailer::Preview
    def failed_payee
      Payment::AttemptMailer.with(attempt: Payment::Attempt.failed.last, expires_at: Payment::EXPIRATION_PERIOD.from_now).failed_payee
    end

    def failure_reminder
      Payment::AttemptMailer.with(attempt: Payment::Attempt.failed.last).failure_reminder
    end

  end

end
