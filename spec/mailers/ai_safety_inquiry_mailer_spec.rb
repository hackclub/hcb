# frozen_string_literal: true

require "rails_helper"

RSpec.describe AiSafetyInquiryMailer do
  let(:inquiry) { { name: "Ada Park", email: "ada@example.org", audience: "team", message: "Three researchers.", ref: "newsletter" } }

  describe "#confirmation" do
    it "goes to the submitter with replies to the team inbox and does not echo untrusted message text" do
      mail = described_class.with(**inquiry).confirmation

      expect(mail.to).to eq(["ada@example.org"])
      expect(mail.reply_to).to eq(["aisafety@hackclub.com"])
      expect(mail.cc).to be_blank
      expect(mail.bcc).to be_blank
      expect(mail.subject).to eq("Thanks for reaching out to HCB")
      expect(mail.body.encoded).to include("Hi Ada,")
      expect(mail.body.encoded).not_to include("Three researchers.")
    end

    it "sends matching HTML and plain-text parts" do
      mail = described_class.with(**inquiry).confirmation

      expect(mail.parts.map(&:mime_type)).to contain_exactly("text/plain", "text/html")
      html = Nokogiri::HTML(mail.html_part.body.decoded).at("body")
      html.css("style").each(&:remove) # the layout's CSS uses !important
      [mail.text_part.body.decoded, html.text.squish].each do |body|
        expect(body).to include("Hi Ada,", "will follow up directly within one business day", "reply to this email with it attached", "EIN 81-2908499")
        expect(body).not_to include("Three researchers.", "\u2014", "!")
      end
    end

    # Uses the no-footer layout: the default footer has a phone number and student-focused copy.
    it "has no default footer copy and no em dashes" do
      body = described_class.with(**inquiry).confirmation.body.encoded

      expect(body).not_to include("By the students")
      expect(body).not_to match(/\(\d{3}\)|\d{3}[\s.-]\d{3}[\s.-]\d{4}/)
      expect(body).not_to include("\u2014")
    end

    # The form mails an address the visitor typed, so it must not carry a spammer's link.
    it "leaves out a link-ish name and never echoes message URLs" do
      body = described_class.with(**inquiry, name: "Bob evil.com", message: "see bit.ly/x").confirmation.body.encoded

      expect(body).to include("Hi,")
      expect(body).not_to include("Bob")
      expect(body).not_to include("bit.ly")
    end

    it "tailors the subject and copy for due-diligence requests" do
      mail = described_class.with(**inquiry, audience: "funder", request_type: "diligence").confirmation

      expect(mail.subject).to eq("We received your due-diligence request")
      [mail.text_part.body.decoded, Nokogiri::HTML(mail.html_part.body.decoded).at("body").text.squish].each do |body|
        expect(body).to include("We received your due-diligence request", "IRS determination letter")
        expect(body).not_to include("\u2014", "!")
      end
    end
  end

  describe "#notify_team" do
    it "goes to the team inbox with replies to the submitter" do
      mail = described_class.with(**inquiry).notify_team

      expect(mail.to).to eq(["aisafety@hackclub.com"])
      expect(mail.reply_to).to eq(["ada@example.org"])
      expect(mail.subject).to eq("AI safety inquiry: Funded team or researcher from Ada Park")
      expect(mail.parts.map(&:mime_type)).to contain_exactly("text/plain", "text/html")
      [mail.text_part, mail.html_part].each do |part|
        expect(part.body.decoded).to include("ada@example.org", "Funded team or researcher", "Three researchers.", "newsletter", "/for/ai-safety")
      end
    end

    it "links to the grantmaker guide when the inquiry came from grantmakers" do
      mail = described_class.with(**inquiry, audience: "program", source_page: "grantmakers").notify_team

      [mail.text_part, mail.html_part].each do |part|
        expect(part.body.decoded).to include("/for/ai-safety/grantmakers")
      end
    end

    it "keeps a CRLF in the name out of the headers" do
      mail = described_class.with(**inquiry, name: "Ada\r\nBcc: victim@example.com").notify_team

      expect(mail.reply_to).to eq(["ada@example.org"])
      expect(mail.bcc).to be_blank
      expect(mail.subject).not_to include("\n")
      expect(mail.subject).to eq("AI safety inquiry: Funded team or researcher from Ada Bcc: victim@example.com")
    end
  end
end
