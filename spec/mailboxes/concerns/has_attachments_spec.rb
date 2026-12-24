# frozen_string_literal: true

require "rails_helper"

RSpec.describe HasAttachments do
  # Subclass ApplicationMailbox so the real html/text/body helpers are used.
  let(:mailbox) do
    Class.new(ApplicationMailbox) do
      include HasAttachments

      def initialize(mail) = super(Struct.new(:mail).new(mail))
      def run = set_attachments
    end
  end

  it "embeds inline cid: images before rendering the email body" do
    logo = File.binread(Rails.root.join("public/logo.png"))
    mail = Mail.new do
      html_part { content_type "text/html; charset=UTF-8"; body '<img src="cid:logo123">' }
    end
    mail.attachments.inline["logo.png"] = { content: logo, mime_type: "image/png", content_id: "<logo123>" }

    expect(CloudflareBrowserRun).to receive(:pdf)
      .with(%(<img src="data:image/png;base64,#{Base64.strict_encode64(logo)}">))
      .and_return("%PDF-1.4")

    attachments = mailbox.new(Mail.read_from_string(mail.to_s)).run

    expect(attachments.map { |a| a[:content_type] }).to eq(["application/pdf"])
  end

  it "converts a non-UTF-8 email body to UTF-8 before rendering" do
    raw = "Subject: Receipt\r\nMIME-Version: 1.0\r\nContent-Type: multipart/alternative; boundary=XX\r\n\r\n" \
          "--XX\r\nContent-Type: text/html; charset=iso-8859-1\r\nContent-Transfer-Encoding: quoted-printable\r\n\r\n" \
          "<p>=A9 Shop</p>\r\n--XX--\r\n"

    expect(CloudflareBrowserRun).to receive(:pdf).with("<p>© Shop</p>").and_return("%PDF-1.4")

    mailbox.new(Mail.new(raw)).run
  end

  it "falls back to the text part when the HTML part is blank" do
    mail = Mail.new do
      text_part { body "Order #123 total $4.20" }
      html_part { content_type "text/html; charset=UTF-8"; body "" }
    end

    expect(CloudflareBrowserRun).to receive(:pdf).with("Order #123 total $4.20").and_return("%PDF-1.4")

    attachments = mailbox.new(Mail.read_from_string(mail.to_s)).run

    expect(attachments.map { |a| a[:content_type] }).to eq(["application/pdf"])
  end

  it "renders nothing when every body part is blank" do
    mail = Mail.new do
      text_part { body "" }
      html_part { content_type "text/html; charset=UTF-8"; body "" }
    end

    expect(CloudflareBrowserRun).not_to receive(:pdf)

    expect(mailbox.new(Mail.read_from_string(mail.to_s)).run).to be_nil
  end

  it "falls back to the text part when a forwarded .eml has a blank HTML part" do
    forwarded = Mail.new do
      subject "Receipt"
      text_part { body "Forwarded receipt text" }
      html_part { content_type "text/html; charset=UTF-8"; body "" }
    end
    mail = Mail.new { text_part { body "See attached" } }
    mail.attachments["receipt.eml"] = { content: forwarded.to_s, mime_type: "message/rfc822" }

    expect(CloudflareBrowserRun).to receive(:pdf).with("Forwarded receipt text").and_return("%PDF-1.4")

    attachments = mailbox.new(Mail.read_from_string(mail.to_s)).run

    expect(attachments.map { |a| a[:filename] }).to eq(["EML_Receipt.pdf"])
  end
end
