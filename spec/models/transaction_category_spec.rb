# frozen_string_literal: true

require "rails_helper"

RSpec.describe TransactionCategory do
  describe "slug" do
    it "must be present" do
      instance = described_class.new(slug: "")
      instance.validate
      expect(instance.errors[:slug]).to include("can't be blank")
    end

    it "must be unique" do
      _existing = described_class.create!(slug: "rent")

      instance = described_class.new(slug: "rent")
      instance.validate
      expect(instance.errors[:slug]).to include("has already been taken")
    end

    it "must be part of the list" do
      instance = described_class.new(slug: "energy-drinks")
      instance.validate
      expect(instance.errors[:slug]).to include("is not included in the list")
    end
  end

  describe ".filterable" do
    let(:slugs) { ["hcb-revenue", "repayment", "stripe-fee-reimbursements", "stripe-service-fees", "travel"] }

    before { slugs.each { |slug| described_class.find_or_create_by!(slug:) } }

    it "leaves out HQ-only categories for most organizations" do
      expect(described_class.filterable(create(:event)).pluck(:slug) & slugs).to eq(["travel"])
    end

    it "includes HQ-only categories for HCB's own organization" do
      hcb = create(:event, id: EventMappingEngine::EventIds::HACK_CLUB_BANK)

      expect(described_class.filterable(hcb).pluck(:slug) & slugs).to eq(slugs - ["repayment"])
    end

    it "leaves out HQ-only categories when no organization is chosen yet" do
      expect(described_class.filterable(nil).pluck(:slug) & slugs).to eq(["travel"])
    end

    it "includes Grants only for organizations with card grants, or when none is chosen yet" do
      described_class.find_or_create_by!(slug: "grants")

      expect(described_class.filterable(create(:event, plan_type: Event::Plan::Standard)).pluck(:slug)).not_to include("grants")
      expect(described_class.filterable(create(:event, plan_type: Event::Plan::HackClubAffiliate)).pluck(:slug)).to include("grants")
      expect(described_class.filterable(nil).pluck(:slug)).to include("grants")
    end
  end
end
