# frozen_string_literal: true

require "rails_helper"

RSpec.describe DonationMailer::DeliveryJob do
  include ActiveJob::TestHelper
  include DonationSupport

  let!(:donation) do
    stub_donation_payment_intent_creation
    create(:donation)
  end

  def deliver_receipt
    perform_enqueued_jobs { donation.send_receipt! }
  end

  it "tries a receipt again when its PDF can't be rendered, and attaches it once it can" do
    attempts = 0
    allow(CloudflareBrowserRun).to receive(:pdf) do
      raise Faraday::ServerError, "Cloudflare is down" if (attempts += 1) < 3

      "%PDF-1.4"
    end

    expect { deliver_receipt }.to change { ActionMailer::Base.deliveries.size }.by(1)

    expect(attempts).to eq(3)
    expect(ActionMailer::Base.deliveries.last.attachments.size).to eq(1)
  end

  it "sends the receipt without the PDF once the retries run out" do
    allow(CloudflareBrowserRun).to receive(:pdf).and_raise(Faraday::ServerError.new("Cloudflare is down"))
    allow(Rails.error).to receive(:report)

    expect { deliver_receipt }.to change { ActionMailer::Base.deliveries.size }.by(1)

    # three tries by the job, then one more as the email goes out the ordinary way
    expect(CloudflareBrowserRun).to have_received(:pdf).exactly(4).times
    expect(Rails.error).to have_received(:report).with(an_instance_of(Faraday::ServerError), context: { donation_id: donation.id }).once
    mail = ActionMailer::Base.deliveries.last
    expect(mail.to).to eq([donation.email])
    expect(mail.attachments).to be_empty
    expect(mail.html_part.body.decoded).to include("consider this email a receipt")
  end

  it "still delivers the mailer's other emails" do
    create(:organizer_position, event: donation.event)

    expect { perform_enqueued_jobs { DonationMailer.with(donation:).notification.deliver_later } }.to change { ActionMailer::Base.deliveries.size }.by(1)
  end
end
