# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Announcement block dates", type: :system do
  let_it_be(:user) { create(:user) }
  let_it_be(:event) { create(:event) }

  before_all do
    create(:organizer_position_invite, :accepted, event:, user:, role: :manager)
  end

  before do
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

  it "picks a range with two clicks" do
    visit event_announcements_new_path(event)
    click_on "HCB"
    click_on "Top merchants"

    # The calendar opens on this month, with nothing picked
    first, second = Date.current.beginning_of_month, Date.current.beginning_of_month + 1.day
    within("#insert_top_merchants_modal") do
      [first, second].each { |day| find("button[aria-label='#{day.strftime("%a %b %d %Y")}']").click }
      click_on "Add"
    end

    expect(page).to have_no_css("#insert_top_merchants_modal[open]")
    expect(Announcement::Block::TopMerchants.last.parameters).to include("start_date" => first.iso8601, "end_date" => second.iso8601)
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

  it "saves a blank end date as the day the block is added" do
    visit event_announcements_new_path(event)
    click_on "HCB"
    click_on "Top merchants"

    within("#insert_top_merchants_modal") do
      find("input[aria-label='Start date']").fill_in(with: "2026-01-10")
      click_on "Add"
    end

    expect(page).to have_no_css("#insert_top_merchants_modal[open]")
    expect(Announcement::Block::TopMerchants.last.parameters).to include("start_date" => "2026-01-10", "end_date" => Date.current.iso8601)
  end

  it "asks for an end date when only a future start is picked" do
    visit event_announcements_new_path(event)
    click_on "HCB"
    click_on "Top merchants"

    within("#insert_top_merchants_modal") do
      expect(find("input[aria-label='End date']")[:placeholder]).to eq("Today (when saved)")
      find("input[aria-label='Start date']").fill_in(with: (Date.current + 5.days).iso8601)
      click_on "Add"

      expect(page).to have_text("Pick an end date: a blank one means today, which is before the start date")
    end
    expect(Announcement::Block::TopMerchants.count).to eq(0)
  end

  it "asks for a start date on a donation summary, and clears the message once one is typed" do
    visit event_announcements_new_path(event)
    click_on "HCB"
    click_on "Donation summary"

    within("#insert_donation_summary_modal") do
      find("input[aria-label='Start date']").fill_in(with: "")
      click_on "Add"

      expect(page).to have_text("Pick a start date.")
      expect(page).to have_css("input[aria-label='Start date'][aria-invalid='true']")

      find("input[aria-label='Start date']").fill_in(with: "2026-01-10")
      expect(page).to have_no_text("Pick a start date.")
    end
    expect(Announcement::Block::DonationSummary.count).to eq(0)
  end
end
