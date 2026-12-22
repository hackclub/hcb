# frozen_string_literal: true

require "rails_helper"

RSpec.describe HcbCodeMailbox, type: :mailbox do
  before { allow(CloudflareBrowserRun).to receive(:pdf).and_return("%PDF-1.4") }

  include ActionMailbox::TestHelper

  let!(:user) { create(:user, access_level: :admin) }
  let!(:event) { create(:event) }
  let!(:organizer_position) { create(:organizer_position, event:, user:) }
  let!(:canonical_transaction) { create(:canonical_transaction, hcb_code: "HCB-600-iauth_1234567890abcdefghijklmn") }
  let!(:canonical_event_mapping) { create(:canonical_event_mapping, event:, canonical_transaction:) }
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

  describe "when parts of the email are empty" do
    def process_email(text:, html:)
      mail = Mail.new(from: user.email, to: "receipts+hcb-#{hcb.hashid}@example.com", subject: "Receipt")
      mail.text_part = Mail::Part.new { content_type "text/plain; charset=UTF-8"; body text }
      mail.html_part = Mail::Part.new { content_type "text/html; charset=UTF-8"; body html }

      create_inbound_email_from_source(mail.to_s, status: :processing).tap(&:route)
    end

    it "bounces an email with no content instead of rendering a blank page" do
      expect(process_email(text: "", html: "")).to have_bounced
      expect(CloudflareBrowserRun).not_to have_received(:pdf)
    end

    it "uses the text part when the HTML part is empty" do
      expect(process_email(text: "Total: $5", html: "")).to have_been_delivered
      expect(CloudflareBrowserRun).to have_received(:pdf).with(a_string_including("Total: $5"))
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
