# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Signing in with a code", type: :system do
  let(:user) { create(:user, full_name: "Fiona Hackworth", phone_number: "+18556254225") }

  def start_login
    allow(LoginCodeMailer).to receive(:send_code).and_wrap_original do |original, email, code|
      @code = code
      original.call(email, code)
    end

    visit auth_users_path
    fill_in "email", with: user.email
    click_button "Continue"
    expect(page).to have_field("login_code")
  end

  it "signs in once the sixth digit is typed, and records the device" do
    start_login
    fill_in "login_code", with: @code

    expect(page).to have_no_field("login_code")
    expect(user.user_sessions.last).to have_attributes(fingerprint: be_present, device_info: /Chrome/, os_info: be_present, timezone: be_present)
    expect(Login::Attempt.count).to eq(1)
  end

  it "keeps a long address on screen and lets you change it on a phone" do
    original_size = page.current_window.size
    page.current_window.resize_to(320, 568)
    user.update!(email: "#{"a" * 50}@example.com")
    start_login

    expect(page).to have_text(user.email)
    expect(evaluate_script("document.documentElement.scrollWidth <= window.innerWidth")).to be(true)
    click_link "Use a different email"
    expect(page).to have_field("Email address", with: "")
  ensure
    page.current_window.resize_to(*original_size) if original_size
  end

  it "lets you correct a wrong code" do
    start_login
    fill_in "login_code", with: (@code == "111-111" ? "222222" : "111111")
    expect(page).to have_css("[role=alert]", text: "Invalid login code")
    expect(page).to have_css("#login_code[aria-invalid=true]")

    fill_in "login_code", with: @code
    expect(page).to have_no_field("login_code")
    expect(user.user_sessions.count).to eq(1)
  end

  it "still signs in, once, when the device details never load and Continue is pressed too" do
    # FingerprintJS waits for this before it starts
    script_id = page.driver.browser.page.command(
      "Page.addScriptToEvaluateOnNewDocument", source: "window.requestIdleCallback = () => {}"
    )["identifier"]

    start_login
    fill_in "login_code", with: @code
    click_button "Continue"

    expect(page).to have_no_field("login_code")
    expect(user.user_sessions.last.fingerprint).to be_blank
    expect(Login::Attempt.count).to eq(1)
  ensure
    page.driver.browser.page.command("Page.removeScriptToEvaluateOnNewDocument", identifier: script_id) if script_id
  end
end
