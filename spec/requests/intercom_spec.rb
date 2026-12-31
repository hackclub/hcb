# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Intercom chat widget", type: :request do
  let_it_be(:user) { create(:user) }
  let_it_be(:event) { create(:event, organizers: [user], is_public: true) }
  let(:secret) { "a" * 32 }

  before do
    allow(Credentials).to receive(:fetch).and_call_original
    stub_keys(app_id: "app123", secret:)
    Flipper.enable(:intercom_widget_2026_12_26)
  end

  def stub_keys(app_id:, secret:)
    allow(Credentials).to receive(:fetch).with(:INTERCOM, :APP_ID).and_return(app_id)
    allow(Credentials).to receive(:fetch).with(:INTERCOM, :API_SECRET).and_return(secret)
  end

  def sign_in(user, **)
    user_session = create(:user_session, user:, expiration_at: 1.hour.from_now, **)
    allow_any_instance_of(SessionsHelper).to receive(:find_current_session).and_return(user_session)
  end

  def help_button
    Nokogiri::HTML(response.body).at_css("#support-trigger")
  end

  it "signs a verified user in to their own support chats" do
    sign_in(user)

    get event_path(event)

    settings = JSON.parse(help_button["data-intercom-settings-value"])
    expect(settings).to include("app_id" => "app123", "custom_launcher_selector" => "##{help_button["id"]}")
    payload, = JWT.decode(settings["intercom_user_jwt"], secret, true, algorithm: "HS256")
    expect(payload).to include("user_id" => user.public_id, "email" => user.email)
    expect(Time.zone.at(payload["exp"])).to be_within(1.minute).of(1.hour.from_now)
  end

  describe "leaving the button a plain help center link" do
    def expect_plain_link
      get event_path(event)

      expect(help_button["href"]).to eq("https://help.hcb.hackclub.com")
      expect(help_button["data-controller"]).to be_nil
      expect(response.body).not_to include("intercom_user_jwt")
    end

    it "does so when signed out" do
      expect_plain_link
    end

    # The token would open the support chats of whoever really owns the email.
    it "does so until the user verifies their email" do
      sign_in(create(:user, verified: false), verified: false)
      expect_plain_link
    end

    it "does so while an admin is impersonating the user" do
      sign_in(user, impersonated_by: create(:user, :make_admin))
      expect_plain_link
    end

    it "does so when the flag is off" do
      Flipper.disable(:intercom_widget_2026_12_26)
      sign_in(user)
      expect_plain_link
    end

    it "does so without the Intercom keys" do
      stub_keys(app_id: "", secret: "")
      sign_in(user)
      expect_plain_link
    end
  end

  # The help center runs the same widget on a sibling subdomain, so the cookie
  # has to go for the whole domain, not just this host.
  it "ends the chat session on sign out" do
    host! "hcb.example.com"
    cookies["intercom-session-app123"] = "chat"
    sign_in(user)

    delete logout_users_path

    cleared = Array(response.headers["Set-Cookie"]).flat_map { |header| header.split("\n") }.grep(/\Aintercom-session-app123=;/)
    expect(cleared).to contain_exactly(match(/domain=\.?example\.com;/i).and(match(/expires=Thu, 01 Jan 1970/i)))
  end
end
