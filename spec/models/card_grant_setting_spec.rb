# frozen_string_literal: true

require "rails_helper"

RSpec.describe CardGrantSetting, type: :model do
  describe "#support?" do
    it "is true with either a support message or a support URL" do
      expect(described_class.new(support_message: "Ask us on Slack").support?).to be true
      expect(described_class.new(support_url: "mailto:orpheus@hackclub.com").support?).to be true
    end

    it "is false when neither is set" do
      expect(described_class.new(support_message: "", support_url: nil).support?).to be false
    end

    it "is false when the only support URL isn't safe to link to" do
      expect(described_class.new(support_url: "javascript:alert(1)").support?).to be false
    end
  end

  describe "#support_link" do
    it "returns web and email links" do
      ["https://hackclub.com/slack", "http://example.com", "HTTPS://example.com", "mailto:orpheus@hackclub.com", "mailto:orpheus@hackclub.com?subject=My grant"].each do |url|
        expect(described_class.new(support_url: url).support_link).to eq(url)
      end
    end

    it "ignores surrounding whitespace" do
      expect(described_class.new(support_url: " https://example.com\n").support_link).to eq("https://example.com")
    end

    it "is nil for anything else" do
      [nil, "", "javascript:alert(1)", " JavaScript:alert(1)", "java\nscript:alert(1)", "javascript:alert(1)\nhttps://example.com", "data:text/html,<script>alert(1)</script>", "orpheus@hackclub.com", "hackclub.com", "//example.com", "mailto:"].each do |url|
        expect(described_class.new(support_url: url).support_link).to be_nil, "expected no link for #{url.inspect}"
      end
    end
  end

  describe "support_url validation" do
    let(:setting) { create(:card_grant_setting) }

    it "accepts web links, email links and blanks" do
      ["https://example.com", "mailto:orpheus@hackclub.com", "", nil].each do |url|
        setting.support_url = url
        expect(setting).to be_valid, "expected #{url.inspect} to be valid"
      end
    end

    it "refuses unsafe links, bare email addresses and bare domains" do
      ["javascript:alert(1)", "data:text/html,hi", "orpheus@hackclub.com", "hackclub.com"].each do |url|
        setting.support_url = url
        expect(setting).not_to be_valid, "expected #{url.inspect} to be invalid"
        expect(setting.errors[:support_url].first).to include("must start with https://")
      end
    end

    it "doesn't block other changes when an old value is invalid" do
      setting.update_columns(support_url: "orpheus@hackclub.com")

      expect(setting.reload.update(invite_message: "Hello!", support_url: "orpheus@hackclub.com")).to be true
    end
  end

  describe "#slack_support?" do
    it "is true for a Slack URL" do
      expect(described_class.new(support_url: "https://hackclub.slack.com/archives/C123").slack_support?).to be true
    end

    it "is false for a non-Slack URL" do
      expect(described_class.new(support_url: "https://hackclub.com").slack_support?).to be false
    end

    it "is false for an invalid mailto URL instead of raising" do
      expect(described_class.new(support_url: "mailto:tagless.hackclub.com").slack_support?).to be false
    end
  end

  describe "length limits" do
    let(:setting) { create(:card_grant_setting) }

    it "allows up to 255 characters" do
      { invite_message: "a", support_message: "a", support_url: "https://example.com/" }.each do |attribute, start|
        setting.public_send(:"#{attribute}=", start.ljust(255, "a"))
        expect(setting).to be_valid

        setting.public_send(:"#{attribute}=", start.ljust(256, "a"))
        expect(setting).not_to be_valid
        expect(setting.errors[attribute]).to include("is too long (maximum is 255 characters)")
        setting.restore_attributes
      end
    end

    it "doesn't block other changes when an old value is too long" do
      setting.update_columns(support_message: "a" * 256)

      expect(setting.reload.update(invite_message: "Hello!")).to be true
    end
  end
end
