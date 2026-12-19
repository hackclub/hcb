# frozen_string_literal: true

class ChargeDispute
  # Reminds organizers of disputes that still need a response shortly before
  # they're asked to respond by.
  class DeadlineReminderJob < ApplicationJob
    queue_as :low

    def perform
      remind_before = ChargeDispute::RESPONSE_BUFFER + ChargeDispute::REMINDER_LEAD_TIME

      ChargeDispute.needs_response
                   .where(deadline_reminder_sent_at: nil)
                   .where(evidence_due_by: Time.current..remind_before.from_now)
                   # Organizers were just emailed about disputes that opened this close to their deadline
                   .where(created_at: ...1.day.ago)
                   .find_each do |charge_dispute|
        charge_dispute.update!(deadline_reminder_sent_at: Time.current)
        ChargeDisputeMailer.with(charge_dispute:).deadline_approaching.deliver_later
      end
    end

  end

end
