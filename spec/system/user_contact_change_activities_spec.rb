# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Email and phone changes in the activity feed", type: :system do
  let_it_be(:user) { create(:user, full_name: "Jane Doe", email: "jane@old.example") }
  let_it_be(:admin) { create(:user, :make_admin, full_name: "Admin Person") }

  # PublicActivity's switch is thread-local, and the app server runs in
  # another thread, so `with_tracking` alone wouldn't reach the requests.
  before do
    allow(PublicActivity).to receive(:enabled?).and_return(true)
  end

  # The page renders the feed in both the nav and the main column.
  def feed
    first("turbo-frame#activities-1")
  end

  it "shows a user their own email change, from request to confirmation" do
    # The settings form requires a phone number.
    user.update!(phone_number: "+18556254225")
    sign_in(user)
    stub_intl_tel_input
    visit edit_user_path(user)

    fill_in "Email", with: "jane@new.example"
    click_on "Save settings"
    expect(page).to have_text("We've sent a verification link to your new email")

    visit my_activities_path
    expect(feed).to have_text("You requested to change your email to jane@new.example")
    expect(feed).to have_no_text("You changed your email")

    email_update = user.email_updates.sole
    visit verify_email_updates_path(verification_token: email_update.verification_token)
    visit authorize_email_updates_path(authorization_token: email_update.authorization_token)
    expect(page).to have_text("We've updated your email address to jane@new.example.")

    visit my_activities_path
    expect(feed).to have_text("You changed your email from jane@old.example to jane@new.example")
    expect(feed).to have_text("You requested to change your email to jane@new.example")
    expect(feed).to have_link(href: settings_security_path)
  end

  it "tells a user when an admin changed their email and phone number" do
    user.update!(phone_number: "+18556254225")
    User::EmailUpdate.create!(user:, original: user.email, replacement: "jane@new.example", updated_by: admin)
    PaperTrail.request(whodunnit: admin.id.to_s) do
      user.update!(phone_number: "+14155550123")
    end

    sign_in(user)
    visit my_activities_path

    expect(feed).to have_text("Admin Person changed your email from jane@old.example to jane@new.example")
    expect(feed).to have_text("Admin Person changed your phone number to ••• 0123")
    expect(feed).to have_text("You added ••• 4225 as your phone number")
    expect(feed).to have_no_text("4155550123")
    expect(feed).to have_no_text("8556254225")
  end

  it "tells a user when their phone number was removed" do
    user.update!(phone_number: "+18556254225")
    user.update!(phone_number: nil)

    sign_in(user)
    visit my_activities_path

    expect(feed).to have_text("You removed your phone number")
  end

  it "shows admins only the email's domain and a masked phone number" do
    user.update!(phone_number: "+18556254225")
    User::EmailUpdate.create!(user:, original: user.email, replacement: "jane@new.example", updated_by: user)

    sign_in(admin)
    visit my_activities_path
    page.driver.set_cookie("admin_activities", "everyone")
    visit my_activities_path

    expect(feed).to have_text("Jane Doe requested to change their email to …@new.example")
    expect(feed).to have_text("Jane Doe added ••• 4225 as their phone number")
    expect(feed).to have_no_text("jane@new.example")
    expect(feed).to have_link(href: security_user_path(user))
  end

  it "doesn't show a user's email or phone changes in their organization's audit log" do
    event = create(:event)
    create(:organizer_position, user:, event:, role: :manager)
    user.update!(phone_number: "+18556254225")
    User::EmailUpdate.create!(user:, original: user.email, replacement: "jane@new.example", updated_by: user)

    sign_in(user)
    visit my_activities_path
    expect(feed).to have_text("You requested to change your email")

    visit edit_event_path(event, tab: "audit_log")
    expect(page).to have_css("#activities-1")
    expect(page).to have_no_text("requested to change")
    expect(page).to have_no_text("phone number")
  end
end
