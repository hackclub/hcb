# frozen_string_literal: true

require "rails_helper"

RSpec.describe Governance::Admin::Transfer::ApprovalAttempt do
  describe "#denial_summary" do
    it "summarizes an over-limit denial from the snapshotted limit" do
      attempt = described_class.new(
        result: :denied,
        denial_reason: :insufficient_limit,
        current_limit_amount_cents: 1_000_00,
        current_limit_remaining_amount_cents: 50_00
      )

      expect(attempt.denial_summary).to eq("Over limit: $50.00 of $1,000.00 remaining")
    end

    it "summarizes an impersonation denial" do
      attempt = described_class.new(result: :denied, denial_reason: :impersonation)

      expect(attempt.denial_summary).to eq("Attempted during an impersonation session")
    end

    it "returns nil when the attempt wasn't denied" do
      expect(described_class.new(result: :approved).denial_summary).to be_nil
    end
  end
end
