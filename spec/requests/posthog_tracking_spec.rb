# frozen_string_literal: true

require "rails_helper"

RSpec.describe "PostHog tracking config", type: :request do
  let(:event) { create(:event) }
  let(:api_key) { "phc_test_key" }

  def sign_in_with(session)
    allow_any_instance_of(SessionsHelper)
      .to receive(:find_current_session)
      .and_return(session)
  end

  def posthog_config
    doc = Nokogiri::HTML(response.body)
    meta = doc.at_css('meta[name="posthog-config"]')
    meta ? JSON.parse(meta["content"]) : nil
  end

  before do
    allow(TurnstileService).to receive_messages(site_key: "0x0000site", secret_key: "0x0000secret")
    allow(PosthogService).to receive_messages(
      enabled?: true,
      api_key:,
      proxy_path: "/ingest",
      ui_host: "https://us.posthog.com"
    )
  end

  it "does not render config when PosthogService is disabled" do
    allow(PosthogService).to receive(:enabled?).and_return(false)
    user = create(:user, sessions_reported: true)
    sign_in_with(create(:user_session, user:, expiration_at: 1.hour.from_now))

    get my_settings_path

    expect(posthog_config).to be_nil
  end

  it "renders config with user info when the signed-in user opted into sessions_reported" do
    user = create(:user, full_name: "Ada Lovelace", email: "ada@example.com", sessions_reported: true)
    sign_in_with(create(:user_session, user:, expiration_at: 1.hour.from_now))

    get my_settings_path

    expect(posthog_config).to eq(
      "apiKey"  => api_key,
      "apiHost" => "/ingest",
      "uiHost"  => "https://us.posthog.com",
      "user"    => {
        "id"      => user.id.to_s,
        "name"    => "Ada Lovelace",
        "email"   => "ada@example.com",
        "admin"   => false,
        "auditor" => false,
      }
    )
  end

  it "does not render config when the signed-in user has sessions_reported disabled, even on donation pages" do
    user = create(:user, sessions_reported: false)
    sign_in_with(create(:user_session, user:, expiration_at: 1.hour.from_now))

    get start_donation_donations_path(event.slug)

    expect(posthog_config).to be_nil
  end

  it "renders anonymous config on donation pages for logged-out visitors" do
    get start_donation_donations_path(event.slug)

    expect(posthog_config).to eq(
      "apiKey"  => api_key,
      "apiHost" => "/ingest",
      "uiHost"  => "https://us.posthog.com",
      "user"    => nil
    )
  end

  it "does not render config on non-donation pages for logged-out visitors" do
    get auth_users_path

    expect(posthog_config).to be_nil
  end

  it "does not render config during an impersonated session even if the target user opted in" do
    admin = create(:user, :make_admin)
    user = create(:user, sessions_reported: true)
    sign_in_with(create(:user_session, user:, impersonated_by: admin, expiration_at: 1.hour.from_now))

    get my_settings_path

    expect(posthog_config).to be_nil
  end

  it "renders config in the admin layout for an opted-in admin and omits it when opted out" do
    opted_in_admin = create(:user, :make_admin, sessions_reported: true)
    sign_in_with(create(:user_session, user: opted_in_admin, expiration_at: 1.hour.from_now))

    get admin_w9s_path

    expect(response).to have_http_status(:ok)
    expect(posthog_config.dig("user", "id")).to eq(opted_in_admin.id.to_s)
    expect(posthog_config.dig("user", "admin")).to be true
    expect(posthog_config["route"]).to eq(
      "controller" => "admin/w9s",
      "action"     => "index",
      "method"     => "GET",
      "route"      => "/admin/w9s"
    )
    expect(JSON.parse(response.headers["X-HCB-Route"])).to eq(posthog_config["route"])

    opted_out_admin = create(:user, :make_admin, sessions_reported: false)
    sign_in_with(create(:user_session, user: opted_out_admin, expiration_at: 1.hour.from_now))

    get admin_w9s_path

    expect(response).to have_http_status(:ok)
    expect(posthog_config).to be_nil
    expect(response.headers["X-HCB-Route"]).to be_nil
  end

  it "emits parameterized route templates without raw IDs and omits route metadata for non-staff" do
    user = create(:user, sessions_reported: true)
    sign_in_with(create(:user_session, user:, expiration_at: 1.hour.from_now))

    get my_settings_path

    expect(posthog_config["route"]).to be_nil
    expect(response.headers["X-HCB-Route"]).to be_nil

    admin = create(:user, :make_admin, sessions_reported: true)
    sign_in_with(create(:user_session, user: admin, expiration_at: 1.hour.from_now))

    get admin_user_path(user)

    expect(response).to have_http_status(:ok)
    expect(posthog_config["route"]).to eq(
      "controller" => "users",
      "action"     => "edit_admin",
      "method"     => "GET",
      "route"      => "/users/:id/admin"
    )
    expect(posthog_config["route"]["route"]).not_to include(user.id.to_s)
  end

  it "carries a redirecting staff mutation across the redirect via completedAction without touching flash" do
    admin = create(:user, :make_admin, sessions_reported: true)
    sign_in_with(create(:user_session, user: admin, expiration_at: 1.hour.from_now))

    post toggle_admin_activities_path

    expect(response).to have_http_status(:found)
    expect(JSON.parse(response.headers["X-HCB-Route"])).to eq(
      "controller" => "my",
      "action"     => "toggle_admin_activities",
      "method"     => "POST",
      "route"      => "/my/toggle_admin_activities"
    )
    expect(flash.to_h).not_to have_key("_posthog_admin_action")

    # A Turbo Frame fetch must not consume completedAction before the next page load.
    get nav_admin_index_path, headers: { "Turbo-Frame" => "admin_nav" }
    expect(JSON.parse(response.headers["X-HCB-Route"])).to include(
      "controller" => "admin",
      "action"     => "nav",
      "method"     => "GET"
    )

    get admin_w9s_path

    expect(posthog_config["completedAction"]).to eq(
      "controller" => "my",
      "action"     => "toggle_admin_activities",
      "method"     => "POST",
      "route"      => "/my/toggle_admin_activities"
    )

    # Consumed once so subsequent page loads do not replay the mutation.
    get admin_w9s_path

    expect(posthog_config["completedAction"]).to be_nil
  end
end
