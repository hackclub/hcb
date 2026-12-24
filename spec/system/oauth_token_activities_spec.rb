# frozen_string_literal: true

require "rails_helper"

RSpec.describe "OAuth app access in the activity feed", type: :system do
  let_it_be(:user) { create(:user, full_name: "Jane Doe") }
  let_it_be(:admin) { create(:user, :make_admin, full_name: "Admin Person") }
  let!(:application) { Doorkeeper::Application.create!(name: "Acme Bot", redirect_uri: "https://example.com/callback", owner: create(:user), scopes: "read write") }

  # PublicActivity's switch is thread-local, and the app server runs in
  # another thread, so `with_tracking` alone wouldn't reach the requests.
  before do
    allow(PublicActivity).to receive(:enabled?).and_return(true)
  end

  # The page renders the feed in both the nav and the main column.
  def feed
    first("turbo-frame#activities-1")
  end

  # What the app does with the server, outside the browser.
  def post_as_app(path, **params)
    response = Net::HTTP.post_form(URI.join(page.server.base_url, path), client_id: application.uid, client_secret: application.plaintext_secret, **params)
    expect(response.code).to eq("200")
    JSON.parse(response.body)
  end

  # Connects the app in the browser, then exchanges the code as the app would.
  def connect_app
    visit "/api/v4/oauth/authorize?#{{ client_id: application.uid, redirect_uri: application.redirect_uri, response_type: "code", scope: "read write" }.to_query}"
    click_on "Connect"
    # The redirect to the app's callback is blocked, so read the code off the grant.
    grant = Timeout.timeout(Capybara.default_max_wait_time) do
      sleep 0.05 until Doorkeeper::AccessGrant.exists?
      Doorkeeper::AccessGrant.sole
    end

    post_as_app("/api/v4/oauth/token", grant_type: "authorization_code", code: grant.token, redirect_uri: application.redirect_uri)
  end

  it "shows a user connecting an app once, however often it refreshes" do
    sign_in(user)
    tokens = connect_app
    3.times { tokens = post_as_app("/api/v4/oauth/token", grant_type: "refresh_token", refresh_token: tokens.fetch("refresh_token")) }

    visit my_activities_path

    expect(feed).to have_text("You authorized Acme Bot to access your account (read, write)", count: 1)
    expect(feed).to have_link(href: settings_security_path)
    ApiToken.find_each { |token| expect(feed).to have_no_text(token.token) }
  end

  it "shows the app signing out" do
    sign_in(user)
    tokens = connect_app
    post_as_app("/api/v4/oauth/revoke", token: tokens.fetch("access_token"))
    post_as_app("/api/v4/oauth/revoke", token: tokens.fetch("refresh_token"))

    visit my_activities_path

    expect(feed).to have_text("You signed out of Acme Bot", count: 1)
    expect(feed).to have_text("You authorized Acme Bot to access your account")
  end

  it "shows a user revoking an app from the security page, once for all its tokens" do
    create_list(:api_token, 2, user:, application:, scopes: "read write")

    sign_in(user)
    visit settings_security_path
    find("a[aria-label='Sign out of this app']").click
    expect(page).to have_no_css("a[aria-label='Sign out of this app']")

    visit my_activities_path
    expect(feed).to have_text("You revoked Acme Bot's access", count: 1)
  end

  it "shows an admin making an app's access permanent, to the admin and to the user" do
    create(:api_token, user:, application:, scopes: "read")

    sign_in(admin)
    visit security_user_path(user)
    click_on "Make eternal"
    expect(page).to have_text("Authorization made eternal.")

    page.driver.set_cookie("admin_activities", "everyone")
    visit my_activities_path
    expect(feed).to have_text("You made Acme Bot's access to Jane Doe's account permanent")
    expect(feed).to have_link(href: security_user_path(user))

    sign_in(user)
    visit my_activities_path
    expect(feed).to have_text("Admin Person made Acme Bot's access to your account permanent")
  end

  it "names the user when an admin views their app activity" do
    token = create(:api_token, user:, application:, scopes: "read write")
    token.create_authorized_activity
    token.create_signed_out_activity

    sign_in(admin)
    page.driver.set_cookie("admin_activities", "everyone")
    visit my_activities_path

    expect(feed).to have_text("Jane Doe authorized Acme Bot to access their account (read, write)")
    expect(feed).to have_text("Jane Doe signed out of Acme Bot")
  end
end
