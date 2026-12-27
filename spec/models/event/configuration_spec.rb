# frozen_string_literal: true

require "rails_helper"

RSpec.describe Event::Configuration, type: :model do
  describe "donation redirect URL" do
    let_it_be(:config) { create(:event).config }

    it "accepts an HTTPS link, and plain HTTP for localhost only" do
      ["https://example.com/thanks", "https://example.com/thanks?from=hcb", "http://localhost:3000/thanks", "  https://example.com  "].each do |url|
        config.donation_redirect_url = url

        expect(config).to be_valid, "expected #{url.inspect} to be accepted"
      end
    end

    it "rejects anything else" do
      ["http://example.com/thanks", "example.com/thanks", "javascript:alert(1)", "https://", "not a link"].each do |url|
        config.donation_redirect_url = url

        expect(config).not_to be_valid, "expected #{url.inspect} to be rejected"
        expect(config.errors[:donation_redirect_url]).to include("must be a link that starts with https://")
      end
    end

    it "doesn't allow plain HTTP to localhost in production" do
      allow(Rails.env).to receive(:production?).and_return(true)
      config.donation_redirect_url = "http://localhost:3000/thanks"

      expect(config).not_to be_valid
    end

    it "rejects a link that's too long" do
      config.donation_redirect_url = "https://example.com/#{"a" * 2000}"

      expect(config).not_to be_valid
    end

    it "treats a blank value as no redirect" do
      config.update!(donation_redirect_url: "  ")

      expect(config.donation_redirect_url).to be_nil
    end
  end
end
