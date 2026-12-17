# frozen_string_literal: true

require "rails_helper"

RSpec.describe DonationMailer do
  include DonationSupport

  describe "#donor_receipt" do
    let(:event) { create(:event, name: "Hack Club Assemble 2026 Hackathon", short_name: "Assemble") }
    let(:donation) do
      stub_donation_payment_intent_creation
      create(:donation, event:)
    end

    before { allow(CloudflareBrowserRun).to receive(:pdf).and_return("%PDF-1.4") }

    it "tells the donor how the charge shows up on their statement" do
      mail = described_class.with(donation:).donor_receipt

      expect(mail.html_part.body.decoded).to include("<strong>HCB* Assemble</strong>")
    end

    it "attaches a PDF receipt rendered from the donation" do
      mail = described_class.with(donation:).donor_receipt.message

      expect(CloudflareBrowserRun).to have_received(:pdf).with(a_string_including("Receipt ID: #{donation.public_id}"))
      expect(mail.attachments.size).to eq(1)
      expect(mail.attachments.first.filename).to eq("hack-club-donation-receipt-#{event.slug}-#{donation.public_id}.pdf")
      expect(mail.attachments.first.mime_type).to eq("application/pdf")
      expect(mail.html_part.body.decoded).to include("find attached a receipt")
    end

    context "when the gift is made on the evening of December 31st in Eastern time" do
      # 8pm ET on New Year's Eve is already January 1st in UTC.
      let(:gift_time) { Time.utc(2027, 1, 1, 1, 0) }

      it "dates the PDF receipt in the year the gift was made" do
        donation.update_columns(created_at: gift_time, in_transit_at: gift_time)

        described_class.with(donation:).donor_receipt.message

        expect(CloudflareBrowserRun).to have_received(:pdf).with(a_string_including("December 31st, 2026"))
        expect(CloudflareBrowserRun).not_to have_received(:pdf).with(a_string_including("January 1st, 2027"))
      end

      it "puts a recurring donation in December, in the subject, the email and the PDF" do
        recurring_donation = RecurringDonation.create!(
          event:,
          name: "Jane Smith",
          email: "jane@example.com",
          amount: 10_00,
          stripe_subscription_id: "sub_test",
          stripe_customer_id: "cus_test"
        )
        donation.update_columns(recurring_donation_id: recurring_donation.id, created_at: gift_time, in_transit_at: gift_time)

        mail = described_class.with(donation:).donor_receipt.message

        expect(mail.subject).to end_with("— December 2026")
        expect(mail.html_part.body.decoded).to include("<strong>December 2026</strong>")
        expect(CloudflareBrowserRun).to have_received(:pdf).with(a_string_including("for the month of December 2026"))
      end
    end

    it "still sends the email, without an attachment, when the PDF fails to render" do
      allow(CloudflareBrowserRun).to receive(:pdf).and_raise(Faraday::ServerError.new("Cloudflare is down"))
      allow(Rails.error).to receive(:report)

      mail = described_class.with(donation:).donor_receipt.message

      expect(Rails.error).to have_received(:report).with(an_instance_of(Faraday::ServerError), context: { donation_id: donation.id })
      expect(mail.attachments).to be_empty
      expect(mail.body.decoded).to include("consider this email a receipt")
    end
  end
end
