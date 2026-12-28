# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Settings autosave", type: :system do
  let(:user) { create(:user, comment_notifications: :all_threads) }

  def sign_in_as(user)
    user_session = create(:user_session, user:, expiration_at: 1.hour.from_now)
    allow_any_instance_of(SessionsHelper).to receive(:find_current_session).and_return(user_session)
  end

  it "saves notification preferences as they change" do
    sign_in_as(user)
    visit settings_notifications_path

    expect(page).to have_text("Changes save automatically")
    choose("user_comment_notifications_no_threads", allow_label_click: true)

    expect(page).to have_text("All changes saved")
    expect(user.reload.comment_notifications).to eq("no_threads")
  end

  it "saves organization details as they're typed, but leaves the URL to the Update button" do
    event = create(:event, organizers: [user], aasm_state: "approved")
    event.organizer_positions.update_all(first_time: false)
    sign_in_as(user)
    visit edit_event_path(event, tab: "details")

    fill_in "Organization URL", with: "#{event.slug}-renamed"
    fill_in "Website URL", with: "https://example.com"

    expect(page).to have_text("All changes saved")
    expect(event.reload).to have_attributes(website: "https://example.com", slug: event.slug)
  end
end
