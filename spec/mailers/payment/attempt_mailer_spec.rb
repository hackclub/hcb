# frozen_string_literal: true

require "rails_helper"

RSpec.describe Payment::AttemptMailer, type: :mailer do
  let_it_be(:payment) { create(:payment, :sent) }
  let(:attempt) { create(:payment_attempt, :failed, payment:, failed_at: Time.utc(2027, 1, 1, 12)) }

  describe "#failed_payee" do
    it "includes the deadline" do
      mail = described_class.with(attempt:, expires_at: Time.utc(2027, 4, 1, 12)).failed_payee

      expect(mail.body.encoded).to include("April 1, 2027")
    end

    it "renders without a deadline, for emails queued before it was added" do
      expect(described_class.with(attempt:).failed_payee.body.encoded).not_to include("will expire")
    end
  end

  describe "#failure_reminder" do
    it "tells the payee how to fix it and when the payment will expire" do
      mail = described_class.with(attempt:).failure_reminder

      expect(mail.to).to match_array(payment.legal_entity.users.map(&:email))
      expect(mail.body.encoded).to include("update your payout information", "April 1, 2027")
    end
  end
end
