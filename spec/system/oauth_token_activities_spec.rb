# frozen_string_literal: true

require "rails_helper"

RSpec.describe "OAuth app access in the activity feed", type: :system do
  let(:user) { create(:user, full_name: "Jane Doe") }
  let(:admin) { create(:user, :make_admin, full_name: "Admin Person") }
  let(:application) { Doorkeeper::Application.create!(name: "Acme Bot", redirect_uri: "https://example.com/callback", owner: create(:user), scopes: "read write") }

  # PublicActivity's switch is thread-local, and the app server runs in
  # another thread, so `with_tracking` alone wouldn't reach the requests.
  before do
    allow(PublicActivity).to receive(:enabled?).and_return(true)
  end

  # The page renders the feed in both the nav and the main column.
  def feed
    first("turbo-frame#activities-1")
  end

  it "shows a user authorizing an app and then revoking it from the security page" do
    token = create(:api_token, user:, application:, scopes: "read write")
    token.create_authorized_activity
    create(:api_token, user:, application:, scopes: "read write")

    sign_in(user)
    visit settings_security_path
    find("a[aria-label='Sign out of this app']").click
    expect(page).to have_no_css("a[aria-label='Sign out of this app']")

    visit my_activities_path
    expect(feed).to have_text("You authorized Acme Bot to access your account (read, write)")
    expect(feed).to have_text("You revoked Acme Bot's access", count: 1)
    expect(feed).to have_link(href: settings_security_path)
    expect(feed).to have_no_text(token.token)
  end

  it "tells a user when an admin made an app's access permanent" do
    token = create(:api_token, user:, application:)
    token.update!(expires_in: nil)
    token.create_made_eternal_activity(owner: admin)

    sign_in(user)
    visit my_activities_path

    expect(feed).to have_text("Admin Person made Acme Bot's access to your account permanent")
  end
end
