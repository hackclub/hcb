# frozen_string_literal: true

require "rails_helper"

RSpec.describe ReceiptBinMailbox do
  before { allow(CloudflareBrowserRun).to receive(:pdf).and_return("%PDF-1.4") }

  include ActionMailbox::TestHelper
  include ActionMailer::TestHelper
  # The helpers above expect a tagged_logger method to be present
  # See https://github.com/rspec/rspec-rails/issues/2545
  attr_reader(:tagged_logger)

  def receive_email(to:, from:, cc: nil)
    receive_inbound_email_from_mail(
      to:,
      from:,
      cc:,
      subject: "Receipt",
      body: <<~BODY,
        Receipt attached
      BODY
      attachments: {
        "logo.png" => File.read(Rails.root.join("public/logo.png"))
      }
    )
  end

  before do
    extract_service = instance_double(ReceiptService::Extract)
    allow(extract_service).to receive(:run!).and_return(nil)
    allow(ReceiptService::Extract).to receive(:new).and_return(extract_service)
  end

  context "with generic addresses" do
    it "finds the user based on the from address" do
      user = create(:user, email: "test@example.com")

      sent_emails = capture_emails do
        receive_email(to: "receipts@hackclub.com", from: user.email)
      end

      expect(user.receipts.count).to eq(1)

      confirmation_email = sent_emails.sole
      expect(confirmation_email.to).to contain_exactly(user.email)
      expect(confirmation_email.text_part.body.to_s).to include("We got your receipt")
    end

    it "supports CCs" do
      user = create(:user, email: "test@example.com")

      sent_emails = capture_emails do
        receive_email(
          to: "hack-clubber@example.com",
          cc: "receipts@hcb.gg",
          from: user.email
        )
      end

      expect(user.receipts.count).to eq(1)

      confirmation_email = sent_emails.sole
      expect(confirmation_email.to).to contain_exactly(user.email)
      expect(confirmation_email.text_part.body.to_s).to include("We got your receipt")
    end

    it "finds the user based on a verified additional receipt email" do
      user = create(:user, email: "primary@example.com")
      user.receipt_emails.create!(email: "work@example.org", verified_at: Time.current)

      sent_emails = capture_emails do
        receive_email(to: "Receipts@HackClub.com", from: "WORK@example.org")
      end

      expect(user.receipts.count).to eq(1)

      confirmation_email = sent_emails.sole
      expect(confirmation_email.to).to contain_exactly("WORK@example.org")
      expect(confirmation_email.text_part.body.to_s).to include("We got your receipt")
    end

    it "rejects an unverified additional receipt email" do
      user = create(:user, email: "primary@example.com")
      user.receipt_emails.create!(email: "pending@example.org")

      sent_emails = capture_emails do
        receive_email(to: "receipts@hackclub.com", from: "pending@example.org")
      end

      expect(ReceiptService::Extract).not_to have_received(:new)
      expect(user.receipts.count).to eq(0)
      expect(sent_emails.sole.to).to contain_exactly("pending@example.org")
      expect(sent_emails.sole.subject).to include("Unknown Receipt Bin inbox")
    end

    [RedisClient::CannotConnectError, ConnectionPool::TimeoutError].each do |error|
      it "sends the confirmation when optional shadow enqueue raises #{error}" do
        user = create(:user, email: "test@example.com")
        create_card_charge(user:)
        Flipper.enable_actor(:receipt_matching_shadow, user)
        allow(Receipt::ShadowMatchJob).to receive(:perform_later).and_raise(error)

        sent_emails = capture_emails do
          receive_email(to: "receipts@hackclub.com", from: user.email)
        end

        expect(Receipt::ShadowMatchJob).to have_received(:perform_later)
        expect(user.receipts.count).to eq(1)
        expect(sent_emails.sole.text_part.body.to_s).to include("We got your receipt")
      end
    end
  end

  context "with a mailbox address" do
    it "finds the user based on the mailbox address" do
      user = create(:user, email: "test@example.com")
      mailbox_address = user.mailbox_addresses.create!
      mailbox_address.mark_activated!

      sent_emails = capture_emails do
        receive_email(to: mailbox_address.address, from: "not-user@example.com")
      end

      expect(user.receipts.count).to eq(1)

      confirmation_email = sent_emails.sole
      expect(confirmation_email.to).to contain_exactly("not-user@example.com")
      expect(confirmation_email.text_part.body.to_s).to include("We got your receipt")
    end

    it "supports CCs" do
      user = create(:user, email: "test@example.com")
      mailbox_address = user.mailbox_addresses.create!
      mailbox_address.mark_activated!

      sent_emails = capture_emails do
        receive_email(
          to: "hack-clubber@example.com",
          cc: mailbox_address.address,
          from: "not-user@example.com"
        )
      end

      expect(user.receipts.count).to eq(1)

      confirmation_email = sent_emails.sole
      expect(confirmation_email.to).to contain_exactly("not-user@example.com")
      expect(confirmation_email.text_part.body.to_s).to include("We got your receipt")
    end
  end
end
