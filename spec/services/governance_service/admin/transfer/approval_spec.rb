# frozen_string_literal: true

require "rails_helper"

RSpec.describe GovernanceService::Admin::Transfer::Approval do
  let(:admin) { create(:user, :make_admin) }
  let!(:limit) { create(:governance_admin_transfer_limit, user: admin, amount_cents: 200_000_00) }

  def approve(amount_cents)
    described_class.new(transfer: create(:disbursement), amount_cents:, user: admin).run
  end

  def grant(amount_cents, duration_in_hours: 36)
    limit.grant_boost(amount_cents:, duration_in_hours:, reason: "One-off grant")
  end

  it "denies a transfer over the usual limit" do
    expect(approve(1_000_000_00)).to eq(false)

    attempt = limit.approval_attempts.last
    expect(attempt).to be_denied_for_insufficient_limit
    expect(attempt.current_limit_boosts).to eq([])
    expect(attempt.current_limit_boost_amount_cents).to eq(0)
  end

  context "with an active boost" do
    let!(:boost) { grant(1_000_000_00) }

    it "approves a transfer the boost covers, snapshots the boost, and uses it up", versioning: true do
      expect(approve(1_000_000_00)).to eq(true)

      attempt = limit.approval_attempts.last
      expect(attempt).to be_approved
      expect(attempt.current_limit_amount_cents).to eq(200_000_00)
      expect(attempt.current_limit_boosts).to eq([boost])
      expect(attempt.reload.read_attribute_before_type_cast(:current_limit_boosts)).to eq(boost.to_s)
      expect(attempt.current_limit_effective_amount_cents).to eq(1_200_000_00)

      expect(limit.reload.boosts.sole).not_to be_active
      expect(limit.versions.where(event: "use_boost")).to exist
      expect(approve(1_00)).to eq(false)
    end

    it "uses up the whole boost even when the transfer only needs part of it" do
      expect(approve(300_000_00)).to eq(true)

      expect(limit.reload.boost_amount_cents).to eq(0)
      expect(approve(1_00)).to eq(false)
    end

    it "leaves the boost alone when the usual limit covers the transfer" do
      expect(approve(200_000_00)).to eq(true)

      expect(limit.reload.boosts.sole).to be_active
      expect(approve(1_000_000_00)).to eq(true)
      expect(limit.reload.boosts.sole).not_to be_active
    end

    it "states the boosted limit when denying" do
      expect(approve(1_200_000_01)).to eq(false)

      expect(limit.approval_attempts.last.denial_message).to include("$1,200,000.00")
      expect(limit.reload.boosts.sole).to be_active
    end

    it "doesn't use the boost when only checking whether a transfer may be approved" do
      service = described_class.new(transfer: create(:disbursement), amount_cents: 1_000_000_00, user: admin)

      expect(service.may_approve?).to eq(true)
      expect(limit.reload.boosts.sole).to be_active
    end
  end

  it "uses the boosts that expire soonest first, and only as many as it needs" do
    later = grant(500_000_00, duration_in_hours: 72)
    sooner = grant(500_000_00, duration_in_hours: 24)

    expect(approve(600_000_00)).to eq(true)

    boosts = limit.reload.boosts
    expect(boosts.find { |b| b.amount_cents == sooner.amount_cents && b.expires_at <= Time.current }).to be_present
    expect(boosts).to include(later)
  end

  it "stops counting the boost once it expires" do
    grant(1_000_000_00, duration_in_hours: 24)

    travel 25.hours do
      expect(approve(1_000_000_00)).to eq(false)
    end
  end
end
