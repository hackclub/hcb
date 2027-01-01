# frozen_string_literal: true

require "rails_helper"

RSpec.describe DonationMailer do
  include DonationSupport

  describe "#donor_receipt" do
    let(:event) { create(:event, name: "Hack Club Assemble 2026 Hackathon", short_name: "Assemble") }
    let(:donation) do
      stub_donation_payment_intent_creation
      # The amount is set afterwards because creating a donation takes it from the stubbed payment intent.
      create(:donation, event:).tap { |donation| donation.update_columns(amount: 50_00) }
    end

    before { allow(CloudflareBrowserRun).to receive(:pdf).and_return("%PDF-1.4") }

    # The HTML the PDF was rendered from, and the email's, with their line breaks and indentation collapsed.
    def pdf_html
      html = nil
      expect(CloudflareBrowserRun).to have_received(:pdf) { |rendered, **| html = rendered }
      html.squish
    end

    def email_html(mail)
      mail.html_part.body.decoded.squish
    end

    def make_recurring(donation, **attributes)
      recurring_donation = RecurringDonation.create!(
        event:,
        name: "Jane Smith",
        email: "jane@example.com",
        amount: 10_00,
        stripe_subscription_id: "sub_test",
        stripe_customer_id: "cus_test",
        **attributes
      )
      donation.update_columns(recurring_donation_id: recurring_donation.id)
      recurring_donation
    end

    it "tells the donor how the charge shows up on their statement" do
      mail = described_class.with(donation:).donor_receipt

      expect(mail.html_part.body.decoded).to include("<strong>HCB* Assemble</strong>")
    end

    it "attaches a PDF receipt rendered from the donation, shrunk to fit one page" do
      mail = described_class.with(donation:).donor_receipt.message

      expect(CloudflareBrowserRun).to have_received(:pdf).with(a_string_including("Receipt ID: #{donation.public_id}"), fit_to_one_page: true)
      expect(mail.attachments.size).to eq(1)
      expect(mail.attachments.first.filename).to eq("hack-club-donation-receipt-#{event.slug}-#{donation.public_id}.pdf")
      expect(mail.attachments.first.mime_type).to eq("application/pdf")
      expect(mail.html_part.body.decoded).to include("find attached a receipt")
    end

    it "acknowledges a tax-deductible donation as a gift" do
      mail = described_class.with(donation:).donor_receipt.message

      expect(mail.subject).to eq("Receipt for your donation to Hack Club Assemble 2026 Hackathon")
      expect(email_html(mail)).to include("generous donation of $50.00 to Hack Club Assemble 2026 Hackathon")
      expect(email_html(mail)).to include("find attached a receipt for your gift.")
      expect(email_html(mail)).to include("no goods or services will be provided")
      expect(pdf_html).to include("Hack Club Gift Acknowledgement - Thank You")
      expect(pdf_html).to include("an acknowledgment of your gift of $50.00 to Hack Club Assemble 2026 Hackathon")
      expect(pdf_html).to include("You will receive no goods or services")
      expect(pdf_html).to include("any questions about this gift")
    end

    context "when the donation isn't tax deductible" do
      before { donation.update!(tax_deductible: false) }

      it "calls it a payment and leaves out the tax language" do
        mail = described_class.with(donation:).donor_receipt.message

        expect(mail.subject).to eq("Receipt for your payment to Hack Club Assemble 2026 Hackathon")
        expect(mail.attachments.first.filename).to eq("hack-club-payment-receipt-#{event.slug}-#{donation.public_id}.pdf")
        expect(email_html(mail)).to include("generous payment of $50.00 to Hack Club Assemble 2026 Hackathon")
        expect(email_html(mail)).to include("find attached a receipt for your payment.")
        expect(email_html(mail)).not_to include("no goods or services")
        expect(pdf_html).to include("Hack Club Payment Receipt - Thank You")
        expect(pdf_html).to include("a receipt for your payment of $50.00 to Hack Club Assemble 2026 Hackathon")
        expect(pdf_html).to include("any questions about this payment")
        expect(pdf_html).not_to include("Gift Acknowledgement")
        expect(pdf_html).not_to include("goods or services")
        expect(pdf_html).not_to include("tax purposes")
      end

      it "calls a recurring one a monthly payment" do
        make_recurring(donation)
        donation.update_columns(created_at: Time.utc(2026, 6, 15, 16, 0))

        mail = described_class.with(donation:).donor_receipt.message

        expect(mail.subject).to eq("Receipt for your payment to Hack Club Assemble 2026 Hackathon — June 2026")
        expect(email_html(mail)).to include("Your payment of $10.00 per month")
        expect(email_html(mail)).to include("find attached a receipt for your payment for the month of <strong>June 2026</strong>")
        expect(email_html(mail)).to include("To cancel your payment or update your payment details")
        expect(pdf_html).to include("a receipt for your monthly payment of $50.00 for the month of June 2026 to Hack Club Assemble 2026 Hackathon")
      end
    end

    context "when the donation is recurring" do
      let!(:recurring_donation) { make_recurring(donation) }

      before { donation.update_columns(created_at: Time.utc(2026, 6, 15, 16, 0)) }

      it "says the monthly donation has started, for its first charge" do
        mail = described_class.with(donation:).donor_receipt.message

        expect(mail.subject).to eq("Receipt for your donation to Hack Club Assemble 2026 Hackathon — June 2026")
        expect(email_html(mail)).to include("Hi Jane Smith,")
        expect(email_html(mail)).to include("Your donation of $10.00 per month to Hack Club Assemble 2026 Hackathon has been started and your card has been charged $50.00.")
        expect(email_html(mail)).to include("find attached a receipt for your gift for the month of <strong>June 2026</strong>")
        expect(email_html(mail)).to include(recurring_donation_url(recurring_donation.url_hash))
        expect(pdf_html).to include("an acknowledgment of your monthly gift of $50.00 for the month of June 2026 to Hack Club Assemble 2026 Hackathon")
      end

      it "says it has renewed, for a later charge" do
        create(:donation, event:).update_columns(recurring_donation_id: recurring_donation.id, created_at: Time.utc(2026, 5, 15, 16, 0))

        mail = described_class.with(donation:).donor_receipt.message

        expect(email_html(mail)).to include("has renewed and your card has been charged $50.00")
        expect(email_html(mail)).not_to include("been started")
      end

      it "says it has renewed, for the first charge after moving off the legacy Stripe account" do
        recurring_donation.update_columns(migrated_from_legacy_stripe_account: true)

        mail = described_class.with(donation:).donor_receipt.message

        expect(email_html(mail)).to include("has renewed")
      end

      it "falls back to the email as the receipt for the month when the PDF fails to render" do
        allow(CloudflareBrowserRun).to receive(:pdf).and_raise(Faraday::ServerError.new("Cloudflare is down"))
        allow(Rails.error).to receive(:report)

        mail = described_class.with(donation:).donor_receipt.message

        expect(mail.attachments).to be_empty
        expect(mail.body.decoded.squish).to include("consider this email a receipt for your gift for the month of <strong>June 2026</strong>")
      end
    end

    context "when the gift is made on the evening of December 31st in Eastern time" do
      # 8pm ET on New Year's Eve is already January 1st in UTC.
      let(:gift_time) { Time.utc(2027, 1, 1, 1, 0) }

      it "dates the PDF receipt in the year the gift was made" do
        donation.update_columns(created_at: gift_time, in_transit_at: gift_time)

        described_class.with(donation:).donor_receipt.message

        expect(pdf_html).to include("December 31st, 2026")
        expect(pdf_html).not_to include("January 1st, 2027")
      end

      it "puts a recurring donation in December, in the subject, the email and the PDF" do
        make_recurring(donation)
        donation.update_columns(created_at: gift_time, in_transit_at: gift_time)

        mail = described_class.with(donation:).donor_receipt.message

        expect(mail.subject).to end_with("— December 2026")
        expect(mail.html_part.body.decoded).to include("<strong>December 2026</strong>")
        expect(pdf_html).to include("for the month of December 2026")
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

    context "when asked to retry the PDF" do
      it "raises instead of sending without it when the renderer fails" do
        allow(CloudflareBrowserRun).to receive(:pdf).and_raise(Faraday::ServerError.new("Cloudflare is down"))

        expect { described_class.with(donation:, retry_pdf: true).donor_receipt.message }.to raise_error(DonationMailer::ReceiptPdfUnavailable)
      end

      it "still sends without it when the failure isn't the renderer's" do
        allow(CloudflareBrowserRun).to receive(:pdf).and_raise(PDF::Reader::MalformedPDFError)
        allow(Rails.error).to receive(:report)

        mail = described_class.with(donation:, retry_pdf: true).donor_receipt.message

        expect(Rails.error).to have_received(:report).with(an_instance_of(PDF::Reader::MalformedPDFError), context: { donation_id: donation.id })
        expect(mail.attachments).to be_empty
      end
    end
  end
end
