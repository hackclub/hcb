# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Card grant merchant category picker", type: :system do
  let(:event) { create(:event, :with_positive_balance, plan_type: Event::Plan::HackClubAffiliate) }
  let!(:card_grant_setting) { create(:card_grant_setting, event:, category_lock: ["bakeries", "retired_category"], banned_categories: ["betting_casino_gambling"]) }

  def visit_settings_as(role)
    user = create(:user)
    create(:organizer_position, user:, event:, role:, first_time: false)
    sign_in(user)
    visit edit_event_path(event, tab: "card_grants")
  end

  it "adds categories with the combobox and removes them, keeping ones it doesn't list" do
    visit_settings_as(:manager)

    fill_in "Approved merchant categories", with: "fast food"
    find("#category_lock_picker [role=option]", text: "Fast Food Restaurants").click
    expect(page).to have_field("Approved merchant categories", with: "")

    fill_in "Approved merchant categories", with: "book_stores"
    find_field("Approved merchant categories").send_keys(:enter)
    fill_in "Approved merchant categories", with: "bakeries"
    find_field("Approved merchant categories").send_keys(:enter)

    within("#category_lock_picker") do
      expect(page).to have_css(".badge", text: "Bakeries", count: 1)
      find(".badge", text: "Bakeries").find("button[aria-label=Remove]").click
      find(".badge", text: "Book Stores").find("button[aria-label=Remove]").click
    end

    click_on "Update", match: :first

    expect(page).to have_css("#category_lock_picker .badge", text: "Fast Food Restaurants")
    expect(card_grant_setting.reload.category_lock).to eq(["retired_category", "fast_food_restaurants"])
    expect(card_grant_setting.banned_categories).to eq(["betting_casino_gambling"])
  end

  it "clears a list once every category is removed" do
    visit_settings_as(:manager)

    find("#banned_categories_picker button[aria-label=Remove]").click
    click_on "Update", match: :first

    expect(page).to have_no_css("#banned_categories_picker .badge")
    expect(card_grant_setting.reload.banned_categories).to eq([])
    expect(card_grant_setting.category_lock).to eq(["bakeries", "retired_category"])
  end

  it "shows a member the picked categories without letting them change them" do
    visit_settings_as(:member)

    within("#category_lock_picker") do
      expect(page).to have_css(".badge", text: "Bakeries")
      expect(page).to have_css(".badge", text: "retired_category")
      expect(page).to have_no_css("button[aria-label=Remove]")
    end
    expect(page).to have_field("Approved merchant categories", disabled: true)
  end
end
