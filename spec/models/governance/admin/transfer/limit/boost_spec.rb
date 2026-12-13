# frozen_string_literal: true

require "rails_helper"

RSpec.describe Governance::Admin::Transfer::Limit::Boost do
  let(:expires_at) { Time.zone.parse("2026-12-15 18:00:00 UTC") }

  it "is written as amount_cents@expires_at" do
    expect(described_class.new(amount_cents: 500_000_00, expires_at:).to_s).to eq("50000000@2026-12-15T18:00:00Z")
  end

  it "parses what it writes" do
    boost = described_class.new(amount_cents: 500_000_00, expires_at:)

    expect(described_class.parse(boost.to_s)).to eq(boost)
  end

  it "rounds its expiry to the second, as it's stored" do
    boost = described_class.new(amount_cents: 1, expires_at: expires_at + 0.75.seconds)

    expect(boost.expires_at).to eq(expires_at)
  end

  it "is active until it expires" do
    boost = described_class.new(amount_cents: 1, expires_at:)

    expect(boost.active?(expires_at - 1.second)).to eq(true)
    expect(boost.active?(expires_at)).to eq(false)
  end

  describe described_class::ListCoder do
    it "round-trips a list of boosts through a comma-separated string" do
      boosts = [
        Governance::Admin::Transfer::Limit::Boost.new(amount_cents: 1_00, expires_at:),
        Governance::Admin::Transfer::Limit::Boost.new(amount_cents: 2_00, expires_at: expires_at + 1.day),
      ]

      string = described_class.dump(boosts)

      expect(string).to eq("100@2026-12-15T18:00:00Z,200@2026-12-16T18:00:00Z")
      expect(described_class.load(string)).to eq(boosts)
    end

    it "stores no boosts as nil, and loads nil as no boosts" do
      expect(described_class.dump([])).to be_nil
      expect(described_class.load(nil)).to eq([])
    end
  end
end
