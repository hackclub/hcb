# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Intercom chat widget", type: :system do
  let_it_be(:user) { create(:user) }
  let_it_be(:event) { create(:event, organizers: [user], is_public: true) }

  before do
    # Skip the first-visit welcome overlay, which covers the user menu
    event.organizer_positions.update_all(first_time: false)
    allow(Credentials).to receive(:fetch).and_call_original
    allow(Credentials).to receive(:fetch).with(:INTERCOM, :APP_ID).and_return("app123")
    allow(Credentials).to receive(:fetch).with(:INTERCOM, :API_SECRET).and_return("a" * 32)
    Flipper.enable(:intercom_widget_2026_12_26)
    sign_in(user)
  end

  # Intercom's script starts the widget on every turbo:load that has settings,
  # including the one just before Turbo reloads the page after signing out.
  it "doesn't start again while signing out" do
    visit event_path(event)
    expect(page.evaluate_script("window.intercomSettings.app_id")).to eq("app123")
    page.execute_script(<<~JS)
      addEventListener("turbo:load", () => sessionStorage.setItem("startedAgain", "intercomSettings" in window))
    JS

    find(".user-menu-trigger").click
    click_link "Sign out"

    expect(page).to have_current_path(auth_users_path, ignore_query: true)
    expect(page.evaluate_script("sessionStorage.getItem('startedAgain')")).to eq("false")
  end
end
