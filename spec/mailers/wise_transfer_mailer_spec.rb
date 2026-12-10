# frozen_string_literal: true

require "rails_helper"

RSpec.describe WiseTransferMailer, type: :mailer do
  describe "#notify_failed" do
    it "frames the failed transfer as a local bank transfer and clarifies no Wise account is needed" do
      event = create(:event)
      user = create(:user, email: "organizer@example.com")
      wise_transfer = WiseTransfer.create!(
        event:,
        user:,
        recipient_name: "Alice Smith",
        recipient_email: "alice@example.com",
        recipient_country: :GB,
        currency: "GBP",
        amount_cents: 100_00,
        quoted_usd_amount_cents: 125_00,
        payment_for: "Venue deposit",
        address_line1: "17 Oakfield Close",
        address_city: "Sheffield",
        address_state: "South Yorkshire",
        address_postal_code: "S1 2AB"
      )
      ledger_item = create(:ledger_item)
      allow(wise_transfer).to receive(:ledger_item).and_return(ledger_item)

      mail = described_class.with(wise_transfer:, reason: "Invalid IBAN").notify_failed
      mail.deliver_now

      expect(mail.to).to eq(["organizer@example.com"])
      expect(mail.subject).to eq("[HCB] Local bank transfer to Alice Smith failed to send")

      text = Nokogiri::HTML5.parse(mail.html_part.body.to_s).text.squish
      expect(text).to include("recent local bank transfer to Alice Smith")
      expect(text).to include("they don't need a Wise account")
      expect(text).to include("Invalid IBAN")
    end
  end
end
