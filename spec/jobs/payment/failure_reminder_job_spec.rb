# frozen_string_literal: true

require "rails_helper"

RSpec.describe Payment::FailureReminderJob, type: :job do
  let_it_be(:payee) { create(:payee) }
  let(:payment) { create(:payment, :sent, payee:, created_at: 40.days.ago) }
  let(:attempt) { create(:payment_attempt, :failed, payment:, created_at: 40.days.ago, failed_at: 30.days.ago) }

  def expect_reminder(sent:)
    matcher = have_enqueued_mail(Payment::AttemptMailer, :failure_reminder)
    perform = expect { described_class.perform_now(attempt) }
    sent ? perform.to(matcher) : perform.not_to(matcher)
  end

  it "reminds the payee while the payment is still waiting on a retry" do
    attempt

    expect_reminder(sent: true)
  end

  it "does nothing once the payment has been retried" do
    attempt
    create(:payment_attempt, :sent, payment:)

    expect_reminder(sent: false)
  end

  it "leaves reminders to the latest attempt when a retry also failed" do
    attempt
    create(:payment_attempt, :failed, payment:)

    expect_reminder(sent: false)
  end

  it "does nothing once the payment is closed" do
    attempt

    %w[canceled expired].each do |aasm_state|
      payment.update_columns(aasm_state:)
      attempt.reload

      expect_reminder(sent: false)
    end
  end

  it "does nothing once the deadline has passed" do
    attempt.update_columns(failed_at: 91.days.ago)

    expect_reminder(sent: false)
  end
end
