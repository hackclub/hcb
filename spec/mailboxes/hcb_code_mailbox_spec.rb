# frozen_string_literal: true

require "rails_helper"

RSpec.describe HcbCodeMailbox, type: :mailbox do
  before { allow(CloudflareBrowserRun).to receive(:pdf).and_return("%PDF-1.4") }

  include ActionMailbox::TestHelper

  let_it_be(:user) { create(:user, access_level: :admin) }
  let_it_be(:event) { create(:event) }
  let_it_be(:organizer_position) { create(:organizer_position, event:, user:) }
  let_it_be(:canonical_transaction) { create(:canonical_transaction, hcb_code: "HCB-600-iauth_1234567890abcdefghijklmn") }
  let_it_be(:canonical_event_mapping) { create(:canonical_event_mapping, event:, canonical_transaction:) }
  let!(:receipt_filepath) { file_fixture("receipt.png") }
  let!(:hcb) { canonical_transaction.local_hcb_code }

  it "routes email to mailbox" do
    expect(HcbCodeMailbox)
      .to receive_inbound_email(to: "receipts+hcb-#{hcb.hashid}@example.com")
  end

  it "marks email as delivered" do
    mail = Mail.new do |m|
      m.from user.email
      m.to "receipts+hcb-#{hcb.hashid}@example.com"
      m.add_file Rails.root.join(receipt_filepath).to_s
    end

    mail_processed = create_inbound_email_from_source(mail.to_s, status: :processing).tap(&:route)

    expect(mail_processed).to have_been_delivered
  end

  it "attaches the receipt to the transaction's ledger item" do
    mail = Mail.new do |m|
      m.from user.email
      m.to "receipts+hcb-#{hcb.hashid}@example.com"
      m.add_file Rails.root.join(receipt_filepath).to_s
    end

    create_inbound_email_from_source(mail.to_s, status: :processing).tap(&:route)

    expect(Receipt.sole).to have_attributes(user:, receiptable: hcb.reload.ledger_item, upload_method: "email_hcb_code")
  end

  describe "when an attachment is not really an image or PDF" do
    # The extension makes the email declare a PDF, but the bytes are HTML.
    let(:fake_pdf) { { filename: "receipt.pdf", content: "<html><body>Not a PDF</body></html>" } }

    it "skips it and keeps the other attachments" do
      mail = Mail.new do |m|
        m.from user.email
        m.to "receipts+hcb-#{hcb.hashid}@example.com"
        m.add_file Rails.root.join(receipt_filepath).to_s
        m.add_file fake_pdf
      end

      expect(process(mail)).to have_been_delivered
      expect(Receipt.sole.file.filename.to_s).to eq("receipt.png")
    end

    it "bounces the email when it was the only attachment" do
      mail = Mail.new do |m|
        m.from user.email
        m.to "receipts+hcb-#{hcb.hashid}@example.com"
        m.add_file fake_pdf
      end

      expect { expect(process(mail)).to have_bounced }.not_to change(Receipt, :count)
    end
  end

  it "marks email as bounced if sent by non-user" do
    mail = Mail.new do |m|
      m.from "non-user@example.com"
      m.to "receipts+hcb-#{hcb.hashid}@example.com"
      m.add_file Rails.root.join(receipt_filepath).to_s
    end

    mail_processed = create_inbound_email_from_source(mail.to_s, status: :processing).tap(&:route)

    expect(mail_processed).to have_bounced
  end

  it "doesn't repeat the subject or send replies elsewhere when From and To are forged" do
    mail = Mail.new do |m|
      m.from "victim@example.com"
      m.to "receipts+hcb-#{hcb.hashid}@evil.example"
      m.subject "Verify your card at https://evil.example"
    end

    expect { expect(process(mail)).to have_bounced }.to have_enqueued_mail(HcbCodeMailer, :bounce_missing_attachment)
    perform_enqueued_jobs

    bounce = ActionMailer::Base.deliveries.last
    expect(bounce.to).to eq(["victim@example.com"])
    expect(bounce.subject).to eq("Missing attachment(s)")
    expect(bounce.reply_to).to be_nil
    expect(bounce.encoded).not_to include("evil.example")
  end

  describe "when the sender may not upload to the transaction" do
    let(:mail) do
      Mail.new do |m|
        m.from user.email
        m.to "receipts+hcb-#{hcb.hashid}@example.com"
        m.add_file Rails.root.join(receipt_filepath).to_s
      end
    end

    it "bounces the email for a denial" do
      user.update!(access_level: :user)
      organizer_position.destroy!

      expect { expect(process(mail)).to have_bounced }.not_to change(Receipt, :count)
    end
  end

  it "marks email as bounced if no attachments or content" do
    mail = Mail.new do |m|
      m.from user.email
      m.to "receipts+hcb-#{hcb.hashid}@example.com"
    end
    mail_processed = process(mail)

    expect(mail_processed).to have_bounced
  end

  it "marks email as bounced if no valid hcb code found" do
    mail = Mail.new do |m|
      m.from user.email
      m.to "receipts+hcb-invalid@example.com"
      m.add_file Rails.root.join(receipt_filepath).to_s
    end
    mail_processed = process(mail)

    expect(mail_processed).to have_bounced
  end
end
