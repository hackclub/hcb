# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Managing followed organizations", type: :system do
  it "stays on the feed after unfollowing the last organization" do
    user = create(:user)
    event = create(:event, is_public: true)
    user.event_follows.create!(event:)
    sign_in(user)

    visit my_feed_path
    click_on "Manage"
    find_link("Unfollow #{event.name}", enable_aria_label: true).click
    click_button "Confirm"

    expect(page).to have_text("Follow a transparent organization")
    expect(page).to have_current_path(my_feed_path)
    expect(page).to have_no_link("Manage")
  end
end
