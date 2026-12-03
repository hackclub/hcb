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
end
