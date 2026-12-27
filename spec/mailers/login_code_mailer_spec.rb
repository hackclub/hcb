# frozen_string_literal: true

require "rails_helper"

RSpec.describe LoginCodeMailer do
  describe "#send_code" do
    it "sends the code in the subject but leaves it out of the stored history" do
      mail = described_class.send_code("user@example.com", "123-456").deliver_now

      expect(mail.subject).to eq("HCB Login Code: 123-456")

      message = Ahoy::Message.last
      expect(message.mailer).to eq("LoginCodeMailer#send_code")
      expect(message.subject).to eq("HCB Login Code: •••-•••")
    end
  end
end
