# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Announcement block dates", type: :system do
  let(:user) { create(:user) }
  let(:event) { create(:event) }

  before do
    create(:organizer_position_invite, :accepted, event:, user:, role: :manager)
    sign_in(user)
  end

  it "inserts a block for the dates picked in its modal" do
    visit event_announcements_new_path(event)
    click_on "HCB"
    click_on "Top merchants"

    within("#insert_top_merchants_modal") do
      find("input[aria-label='Start date']").fill_in(with: "2026-01-10")
      find("input[aria-label='End date']").fill_in(with: "2026-01-20")
      click_on "Add"
    end

    expect(page).to have_no_css("#insert_top_merchants_modal[open]")
    expect(Announcement::Block::TopMerchants.last.parameters).to include("start_date" => "2026-01-10", "end_date" => "2026-01-20")
  end

  it "keeps the prefilled end date when a start day is clicked" do
    visit event_announcements_new_path(event)
    click_on "HCB"
    click_on "Top merchants"

    first_of_month = Date.today.beginning_of_month
    within("#insert_top_merchants_modal") do
      find("button[aria-label='#{first_of_month.strftime("%a %b %d %Y")}']").click
      click_on "Add"
    end

    expect(page).to have_no_css("#insert_top_merchants_modal[open]")
    expect(Announcement::Block::TopMerchants.last.parameters).to include("start_date" => first_of_month.to_s, "end_date" => Date.today.to_s)
  end

  it "flags a typed date it can't read instead of dropping it" do
    visit event_announcements_new_path(event)
    click_on "HCB"
    click_on "Top merchants"

    within("#insert_top_merchants_modal") do
      find("input[aria-label='Start date']").fill_in(with: "2026-02-31")
      click_on "Add"

      expect(page).to have_text("Start date: Enter a date as YYYY-MM-DD.")
      expect(find("input[aria-label='Start date']").value).to eq("2026-02-31")
    end
    expect(Announcement::Block::TopMerchants.count).to eq(0)
  end

  it "asks for an end date before inserting" do
    visit event_announcements_new_path(event)
    click_on "HCB"
    click_on "Top merchants"

    within("#insert_top_merchants_modal") do
      find("input[aria-label='End date']").fill_in(with: "")
      click_on "Add"

      expect(page).to have_text("Pick an end date.")
    end
    expect(Announcement::Block::TopMerchants.count).to eq(0)
  end
end
