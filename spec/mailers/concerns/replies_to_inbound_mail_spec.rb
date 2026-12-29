# frozen_string_literal: true

require "rails_helper"

RSpec.describe RepliesToInboundMail do
  include ActionMailbox::TestHelper

  let(:from) { "someone+visit-evil.example@example.com" }
  let(:inbound_email) do
    create_inbound_email_from_source(<<~EML)
      From: Your card is frozen <#{from}>
      To: receipts@hcb.gg
      Subject: Verify your card at https://evil.example
      Message-ID: <inbound@example.com>
      References: <victims-thread@example.com>

      Verify your card at https://evil.example
    EML
  end

  {
    CommentMailer                => {
      bounce_missing_comment: "Unknown comment",
    },
    HcbCodeMailer                => {
      bounce_missing_user: "Unknown email address",
      bounce_missing_hcb: "Unknown transaction",
      bounce_missing_attachment: "Missing attachment(s)",
      bounce_success: "Thank you for your receipt!",
      bounce_error: "An unknown error occurred",
    },
    ReceiptBinMailer             => {
      bounce_missing_user: "Unknown Receipt Bin inbox",
      bounce_missing_attachment: "Missing attachment(s)",
      bounce_success: "Thank you for your receipt!",
      bounce_error: "An unknown error occurred",
    },
    Reimbursement::MailboxMailer => {
      bounce_missing_user: "Unknown email address",
      bounce_missing_attachment: "Missing attachment(s)",
      bounce_success: "We've created your reimbursement report!",
      bounce_error: "An unknown error occurred",
    },
  }.each do |mailer, subjects|
    subjects.each do |action, subject|
      it "replies with #{mailer}##{action} without repeating the inbound email" do
        reply = mailer.with(
          mail: inbound_email,
          receipts_count: 1,
          tagged_with: [],
          paired_ledger_items: [],
          report: (create(:reimbursement_report) if mailer == Reimbursement::MailboxMailer)
        ).public_send(action)

        expect(reply.to).to eq([from])
        expect(reply.subject).to eq(subject)
        expect(reply.in_reply_to).to eq("inbound@example.com")
        expect(reply.references).to eq("inbound@example.com")
        # What's left besides the To header, which has to name the recipient.
        expect(reply.encoded.sub(/^To: .*$/, "")).not_to match(/evil\.example|frozen|victims-thread/)
      end
    end
  end

  describe "Reply-To" do
    def reply_to(address)
      HcbCodeMailer.with(mail: inbound_email, reply_to: address).bounce_missing_attachment.reply_to
    end

    it "is the given address when it's one of ours" do
      ["receipts@hcb.gg", "receipts@hackclub.com", "Receipts+hcb-abc@HCB.hackclub.com"].each do |address|
        expect(reply_to(address)).to eq([address])
      end
    end

    it "is left out when it's someone else's address" do
      ["receipts+hcb-abc@evil.example", "receipts@evilhcb.gg", "receipts@hcb.gg.evil.example"].each do |address|
        expect(reply_to(address)).to be_nil
      end
    end
  end
end
