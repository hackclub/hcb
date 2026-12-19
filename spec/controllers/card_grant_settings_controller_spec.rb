# frozen_string_literal: true

require "rails_helper"

RSpec.describe CardGrantSettingsController do
  include SessionSupport

  let(:user) { create(:user) }
  let(:event) { create(:event) }
  let(:card_grant_setting) { create(:card_grant_setting, event:, category_lock: ["bakeries"], banned_categories: ["betting_casino_gambling"]) }

  def update(**attributes)
    patch(:update, params: { id: card_grant_setting.id, card_grant_setting: attributes })
  end

  context "as a manager" do
    before do
      create(:organizer_position, user:, event:, role: :manager)
      create_session(user, verified: true)
    end

    it "clears every category when only the blank placeholder is submitted" do
      update(category_lock: [""], banned_categories: [""])

      card_grant_setting.reload
      expect(card_grant_setting.category_lock).to eq([])
      expect(card_grant_setting.banned_categories).to eq([])
    end

    it "drops the blank placeholder from the picked categories" do
      update(category_lock: ["", "fast_food_restaurants", "book_stores"])

      expect(card_grant_setting.reload.read_attribute_before_type_cast(:category_lock)).to eq("fast_food_restaurants,book_stores")
    end

    it "can't change another organization's settings" do
      other_setting = create(:card_grant_setting, event: create(:event), category_lock: ["bakeries"])

      patch(:update, params: { id: other_setting.id, card_grant_setting: { category_lock: [""] } })

      expect(flash[:error]).to include("not authorized")
      expect(other_setting.reload.category_lock).to eq(["bakeries"])
    end
  end

  context "as a member" do
    before do
      create(:organizer_position, user:, event:, role: :member)
      create_session(user, verified: true)
    end

    it "is not allowed" do
      update(category_lock: [""], banned_categories: [""])

      expect(flash[:error]).to include("not authorized")
      expect(card_grant_setting.reload.category_lock).to eq(["bakeries"])
      expect(card_grant_setting.banned_categories).to eq(["betting_casino_gambling"])
    end
  end
end
