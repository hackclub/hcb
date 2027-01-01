# frozen_string_literal: true

require "rails_helper"

RSpec.describe Api::V5::ProviderErrors do
  [
    Stripe::CardError.new("No such card: ic_123", nil),
    Stripe::InvalidRequestError.new("No such card: ic_123", nil),
  ].each do |exception|
    it "maps #{exception.class} to provider_declined, without Stripe's message" do
      error = described_class.call(exception)

      expect(error).to have_attributes(status: 422, code: "provider_declined")
      expect(error.message).not_to include("ic_123")
    end
  end

  [Stripe::APIConnectionError, Stripe::RateLimitError, Stripe::APIError, Stripe::AuthenticationError].each do |exception_class|
    it "maps #{exception_class} to service_unavailable" do
      expect(described_class.call(exception_class.new("sk_live_123"))).to have_attributes(status: 503, code: "service_unavailable")
    end
  end

  it "reports only the errors that can be a bug on our side" do
    expect(described_class.report?(Stripe::InvalidRequestError.new("Missing param", nil))).to be(true)
    expect(described_class.report?(Stripe::CardError.new("Declined", nil))).to be(false)
    expect(described_class.report?(StandardError.new)).to be(false)
  end

  it "maps nothing else" do
    expect(described_class.call(Stripe::PermissionError.new)).to be_nil
    expect(described_class.call(StandardError.new)).to be_nil
  end

  describe ".register" do
    around do |example|
      registrations = described_class.instance_variable_get(:@registrations)
      described_class.instance_variable_set(:@registrations, registrations.dup)
      example.run
    ensure
      described_class.instance_variable_set(:@registrations, registrations)
    end

    it "adds another provider's errors, and the closest class wins" do
      provider_error = Class.new(StandardError)
      timeout = Class.new(provider_error)
      described_class.register(provider_error, as: :provider_declined)
      described_class.register(timeout, as: :service_unavailable)

      expect(described_class.call(Class.new(provider_error).new).code).to eq("provider_declined")
      expect(described_class.call(timeout.new).code).to eq("service_unavailable")
    end

    it "refuses an unknown kind" do
      expect { described_class.register(StandardError, as: :ignored) }.to raise_error(ArgumentError)
    end
  end
end
