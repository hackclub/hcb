# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Announcement editor", type: :system do
  let_it_be(:user) { create(:user) }
  let_it_be(:event) { create(:event) }

  before_all do
    create(:organizer_position_invite, :accepted, event:, user:, role: :manager)
  end

  before do
    sign_in(user)
  end

  # The toolbar is at the top, so in a long announcement the cursor is offscreen
  it "scrolls back to the cursor after using the toolbar or adding a block" do
    visit event_announcements_new_path(event)
    find("label", exact_text: "Content").click
    expect(page).to have_css(".tiptap:focus", visible: :all)
    page.send_keys("First line", *([:enter] * 50), "Last line")

    find(".format-button", exact_text: "B").click
    expect(page).to have_css(".tiptap p", exact_text: "Last line", obscured: false)

    click_on "HCB"
    click_on "Top merchants"
    within("#insert_top_merchants_modal") do
      find("input[aria-label='Start date']").fill_in(with: "2026-01-10")
      click_on "Add"
    end
    expect(page).to have_no_css("#insert_top_merchants_modal[open]")
    expect(page).to have_css(".tiptap p", exact_text: "Last line", obscured: false)
  end
end
