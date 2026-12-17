# frozen_string_literal: true

require "rails_helper"

RSpec.describe Governance::Admin::Transfer::Limit, type: :model do
  let(:limit) { create(:governance_admin_transfer_limit, amount_cents: 200_000_00) }

  def grant(amount_cents: 1_000_000_00, duration_in_hours: 36, reason: "One-off grant", to: limit)
    to.grant_boost(amount_cents:, duration_in_hours:, reason:)
  end

  describe "#grant_boost" do
    it "adds a boost that expires after the duration" do
      freeze_time do
        boost = grant(duration_in_hours: 48)

        expect(boost.amount_cents).to eq(1_000_000_00)
        expect(boost.expires_at).to eq(48.hours.from_now.change(usec: 0))
        expect(limit.reload.boosts).to eq([boost])
      end
    end

    it "records who granted it and why in the limit's history", versioning: true do
      PaperTrail.request(whodunnit: "123") { grant(reason: "Approving the grant to Example Org") }

      version = limit.versions.find_by!(event: "grant_boost")
      expect(version.whodunnit).to eq("123")
      expect(version.changeset["boost_reason"].last).to eq("Approving the grant to Example Org")
    end

    it "records the reason even when it repeats the last one", versioning: true do
      grant(reason: "Same reason")
      grant(reason: "Same reason")

      expect(limit.versions.where(event: "grant_boost").reorder(:id).last.changeset["boost_reason"].last).to eq("Same reason")
    end

    it "must last at least as long as the limit window, and at most a week" do
      expect(grant(duration_in_hours: 23)).to be_nil
      expect(grant(duration_in_hours: 24)).to be_present
      expect(grant(duration_in_hours: 7 * 24)).to be_present
      expect(grant(duration_in_hours: (7 * 24) + 1)).to be_nil
      expect(grant(duration_in_hours: "abc")).to be_nil
    end

    it "requires a positive amount and a reason" do
      expect(grant(amount_cents: 0)).to be_nil
      expect(grant(amount_cents: -1)).to be_nil
      expect(grant(reason: "")).to be_nil
      expect(limit.errors).to be_present
      expect(limit.reload.boosts).to be_empty
    end
  end

  describe "#effective_amount_cents" do
    it "is the usual amount when there are no boosts" do
      expect(limit.boost_amount_cents).to eq(0)
      expect(limit.effective_amount_cents).to eq(200_000_00)
    end

    it "adds active boosts" do
      grant(amount_cents: 1_000_000_00)
      grant(amount_cents: 50_000_00)

      expect(limit.boost_amount_cents).to eq(1_050_000_00)
      expect(limit.effective_amount_cents).to eq(1_250_000_00)
    end

    it "ignores expired boosts" do
      grant(duration_in_hours: 24)

      travel 25.hours do
        expect(limit.effective_amount_cents).to eq(200_000_00)
      end
    end

    it "ignores other limits' boosts" do
      grant(to: create(:governance_admin_transfer_limit))

      expect(limit.effective_amount_cents).to eq(200_000_00)
    end
  end

  describe "#remaining_amount_cents" do
    it "includes active boosts" do
      grant

      expect(limit.remaining_amount_cents).to eq(1_200_000_00)
    end
  end

  describe "#revoke_boost!", versioning: true do
    it "expires the boost now, and keeps it as a record" do
      boost = grant

      limit.revoke_boost!(boost)

      expect(limit.reload.boosts.sole).not_to be_active
      expect(limit.boost_amount_cents).to eq(0)
      expect(limit.versions.where(event: "revoke_boost")).to exist
    end
  end
end
