# frozen_string_literal: true

require "rails_helper"

RSpec.describe CardGrant::PreAuthorization, type: :model do
  describe "product_url length" do
    let(:event) { create(:event, :with_positive_balance, plan_type: Event::Plan::HackClubAffiliate) }
    let(:pre_authorization) { described_class.create!(card_grant: create(:card_grant, event:, stripe_card: nil)) }

    it "allows up to 2,000 characters" do
      url = "https://example.com/".ljust(2_000, "a")

      expect(pre_authorization.update(product_url: url)).to be(true)
      expect(pre_authorization.update(product_url: "#{url}a")).to be(false)
      expect(pre_authorization.errors[:product_url]).to eq(["is too long (maximum is 2000 characters)"])
    end

    it "doesn't block other changes when an old value is too long" do
      pre_authorization.update_columns(product_url: "https://example.com/".ljust(2_001, "a"))

      expect(pre_authorization.reload.update(extracted_merchant_name: "Example")).to be(true)
    end
  end
end
