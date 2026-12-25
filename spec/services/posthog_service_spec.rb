# frozen_string_literal: true

require "rails_helper"

RSpec.describe PosthogService do
  around do |example|
    original_env = %w[POSTHOG__KEY POSTHOG__HOST POSTHOG__ASSETS_HOST POSTHOG__UI_HOST POSTHOG_ENABLED].index_with { |k| ENV[k] }
    example.run
  ensure
    described_class.shutdown!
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

  describe ".tracking_enabled_for?" do
    let(:opted_in_user) { build(:user, sessions_reported: true) }
    let(:opted_out_user) { build(:user, sessions_reported: false) }

    it "is false when PostHog is disabled even if the user opted in" do
      ENV["POSTHOG__KEY"] = "phc_test_key"
      ENV.delete("POSTHOG_ENABLED")

      expect(described_class.tracking_enabled_for?(opted_in_user)).to be false
    end

    it "is false when the user has not opted into sessions_reported" do
      ENV["POSTHOG__KEY"] = "phc_test_key"
      ENV["POSTHOG_ENABLED"] = "true"

      expect(described_class.tracking_enabled_for?(opted_out_user)).to be false
      expect(described_class.tracking_enabled_for?(nil)).to be false
    end

    it "is true when PostHog is enabled and the user opted in" do
      ENV["POSTHOG__KEY"] = "phc_test_key"
      ENV["POSTHOG_ENABLED"] = "true"

      expect(described_class.tracking_enabled_for?(opted_in_user)).to be true
    end
  end

  describe ".user_identity" do
    it "returns nil for nil" do
      expect(described_class.user_identity(nil)).to be_nil
    end

    it "returns distinct_id and person properties matching frontend PostHog config" do
      user = create(:user, :make_admin, full_name: "Ada Lovelace", email: "ada@example.com")

      expect(described_class.user_identity(user)).to eq(
        distinct_id: user.public_id,
        properties: {
          name: "Ada Lovelace",
          email: "ada@example.com",
          admin: true,
          auditor: true,
        }
      )
    end
  end

  describe ".client and .shutdown!" do
    it "returns nil when disabled" do
      ENV.delete("POSTHOG_ENABLED")
      ENV["POSTHOG__KEY"] = "phc_test_key"

      expect(described_class.client).to be_nil
    end

    it "returns a memoized PostHog::Client in test_mode and resets it on shutdown!" do
      ENV["POSTHOG__KEY"] = "phc_test_key"
      ENV["POSTHOG_ENABLED"] = "true"

      require "posthog"
      expect(PostHog::Client).to receive(:new)
        .with(hash_including(api_key: "phc_test_key", host: "https://us.i.posthog.com", test_mode: true))
        .twice
        .and_call_original

      first = described_class.client
      second = described_class.client

      expect(first).to be_a(PostHog::Client)
      expect(second).to equal(first)

      expect(first).to receive(:shutdown).with(timeout: 5).and_call_original
      described_class.shutdown!

      third = described_class.client
      expect(third).to be_a(PostHog::Client)
      expect(third).not_to equal(first)
    end

    it "creates a fresh client after a PID change without shutting down the parent's client" do
      ENV["POSTHOG__KEY"] = "phc_test_key"
      ENV["POSTHOG_ENABLED"] = "true"

      parent_client = described_class.client
      expect(parent_client).not_to receive(:shutdown)
      allow(Process).to receive(:pid).and_return(Process.pid + 10_000)

      child_client = described_class.client

      expect(child_client).to be_a(PostHog::Client)
      expect(child_client).not_to equal(parent_client)
    end
  end
end
