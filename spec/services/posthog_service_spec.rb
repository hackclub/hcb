# frozen_string_literal: true

require "rails_helper"

RSpec.describe PosthogService do
  around do |example|
    original_env = %w[POSTHOG__KEY POSTHOG__HOST POSTHOG__ASSETS_HOST POSTHOG__UI_HOST POSTHOG_ENABLED].index_with { |k| ENV[k] }
    example.run
  ensure
    original_env.each { |k, v| v.nil? ? ENV.delete(k) : ENV[k] = v }
  end

  describe ".host, .assets_host, and .ui_host" do
    it "defaults to US Cloud hosts" do
      ENV.delete("POSTHOG__HOST")
      ENV.delete("POSTHOG__ASSETS_HOST")
      ENV.delete("POSTHOG__UI_HOST")

      expect(described_class.host).to eq("https://us.i.posthog.com")
      expect(described_class.assets_host).to eq("https://us-assets.i.posthog.com")
      expect(described_class.ui_host).to eq("https://us.posthog.com")
    end

    it "derives EU Cloud assets and UI hosts from POSTHOG__HOST" do
      ENV["POSTHOG__HOST"] = "https://eu.i.posthog.com/"
      ENV.delete("POSTHOG__ASSETS_HOST")
      ENV.delete("POSTHOG__UI_HOST")

      expect(described_class.host).to eq("https://eu.i.posthog.com")
      expect(described_class.assets_host).to eq("https://eu-assets.i.posthog.com")
      expect(described_class.ui_host).to eq("https://eu.posthog.com")
    end

    it "falls back to custom host for self-hosted deployments" do
      ENV["POSTHOG__HOST"] = "https://ph.example.org/"
      ENV.delete("POSTHOG__ASSETS_HOST")
      ENV.delete("POSTHOG__UI_HOST")

      expect(described_class.host).to eq("https://ph.example.org")
      expect(described_class.assets_host).to eq("https://ph.example.org")
      expect(described_class.ui_host).to eq("https://ph.example.org")
    end

    it "honors explicit assets and UI host overrides" do
      ENV["POSTHOG__HOST"] = "https://ph.example.org"
      ENV["POSTHOG__ASSETS_HOST"] = "https://ph-assets.example.org/"
      ENV["POSTHOG__UI_HOST"] = "https://ph-ui.example.org/"

      expect(described_class.assets_host).to eq("https://ph-assets.example.org")
      expect(described_class.ui_host).to eq("https://ph-ui.example.org")
    end
  end

  describe ".enabled?" do
    it "is false in test by default even with a key" do
      ENV["POSTHOG__KEY"] = "phc_test_key"
      ENV.delete("POSTHOG_ENABLED")

      expect(described_class.enabled?).to be false
    end

    it "is true when POSTHOG_ENABLED=true and a key is set" do
      ENV["POSTHOG__KEY"] = "phc_test_key"
      ENV["POSTHOG_ENABLED"] = "true"

      expect(described_class.enabled?).to be true
    end

    it "is false when the key is blank even in production" do
      ENV["POSTHOG__KEY"] = ""
      allow(Rails.env).to receive(:production?).and_return(true)

      expect(described_class.enabled?).to be false
    end

    it "is true in production when a key is configured" do
      ENV["POSTHOG__KEY"] = "phc_prod_key"
      allow(Rails.env).to receive(:production?).and_return(true)

      expect(described_class.enabled?).to be true
    end
  end
end
