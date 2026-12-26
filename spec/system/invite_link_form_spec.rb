# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Creating an invite link", type: :system do
  let_it_be(:user) { create(:user) }
  let_it_be(:event) { create(:event) }

  before do
    create(:organizer_position, user:, event:, role: :manager, first_time: false)
    sign_in(user)
    visit event_team_path(event)
    click_on "Invite"
    within("#invite_member") { click_on "Create" }
  end

  def expect_one_link
    expect(page).to have_css("#invite_links_section [aria-label='Deactivate invite link']")
    expect(page).to have_no_field("expires_on")
    page.driver.wait_for_network_idle
    expect(event.organizer_position_invite_links.count).to eq(1)
  end

  it "creates one link when Continue is clicked" do
    click_on "Continue"

    expect_one_link
  end

  it "creates one link when Enter is pressed in the date" do
    find_field("expires_on").send_keys(:enter)

    expect_one_link
  end
end
