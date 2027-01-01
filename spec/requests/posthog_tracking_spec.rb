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

  def posthog_state_meta
    Nokogiri::HTML(response.body).at_css('meta[name="posthog-state"]')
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
    expect(posthog_state_meta).to be_nil
  end

  it "renders config with user public_id and page context when the signed-in user opted into sessions_reported" do
    user = create(:user, full_name: "Ada Lovelace", email: "ada@example.com", sessions_reported: true)
    sign_in_with(create(:user_session, user:, expiration_at: 1.hour.from_now))

    get my_settings_path

    expect(posthog_state_meta["content"]).to eq("user:#{user.public_id}")
    expect(posthog_state_meta["data-turbo-track"]).to eq("reload")
    expect(response.headers["X-HCB-PostHog-State"]).to eq("user:#{user.public_id}")

    expect(posthog_config).to eq(
      "apiKey"  => api_key,
      "apiHost" => "/ingest",
      "uiHost"  => "https://us.posthog.com",
      "user"    => {
        "id"      => user.public_id,
        "name"    => "Ada Lovelace",
        "email"   => "ada@example.com",
        "admin"   => false,
        "auditor" => false,
      },
      "page"    => {
        "controller"  => "users",
        "action"      => "edit",
        "method"      => "GET",
        "route"       => "/my/settings",
        "viewer_role" => "user",
      }
    )
    expect(response.headers["X-HCB-Route"]).to be_nil
  end

  it "includes org public_id and organizer viewer_role on organization pages for opted-in users" do
    user = create(:user, sessions_reported: true)
    create(:organizer_position, user:, event:, role: :manager)
    sign_in_with(create(:user_session, user:, expiration_at: 1.hour.from_now))

    get event_path(event)

    expect(response).to have_http_status(:ok)
    expect(posthog_config["page"]).to eq(
      "controller"  => "events",
      "action"      => "show",
      "method"      => "GET",
      "route"       => "/:id",
      "org_id"      => event.public_id,
      "viewer_role" => "manager"
    )
  end

  it "does not render config when the signed-in user has sessions_reported disabled, even on donation pages" do
    user = create(:user, sessions_reported: false)
    sign_in_with(create(:user_session, user:, expiration_at: 1.hour.from_now))

    get start_donation_donations_path(event.slug)

    expect(posthog_config).to be_nil
  end

  it "renders anonymous config with route, org_id, and viewer_role on donation pages for logged-out visitors" do
    get start_donation_donations_path(event.slug)

    expect(posthog_config).to eq(
      "apiKey"  => api_key,
      "apiHost" => "/ingest",
      "uiHost"  => "https://us.posthog.com",
      "user"    => nil,
      "page"    => {
        "controller"  => "donations",
        "action"      => "start_donation",
        "method"      => "GET",
        "route"       => "/donations/start/:event_name",
        "org_id"      => event.public_id,
        "viewer_role" => "anonymous",
      }
    )
    expect(posthog_state_meta["content"]).to eq("anon")
    expect(posthog_state_meta["data-turbo-track"]).to eq("reload")
  end

  it "disables PostHog on donation finish and finished pages whose URL carries bearer url_hash" do
    user = create(:user, sessions_reported: true)
    sign_in_with(create(:user_session, user:, expiration_at: 1.hour.from_now))
    allow_any_instance_of(Donation).to receive(:create_stripe_payment_intent)
    donation = create(:donation, event:, amount: 2500, email: "donor@example.com")

    get finish_donation_donations_path(event.slug, donation.url_hash)

    expect(response).to have_http_status(:ok)
    expect(posthog_config).to be_nil
    expect(posthog_state_meta["content"]).to eq("off")
    expect(posthog_state_meta["data-turbo-track"]).to eq("reload")
    expect(response.headers["X-HCB-PostHog-State"]).to eq("off")

    get finished_donation_donations_path(event.slug, donation.url_hash)

    expect(response).to have_http_status(:ok)
    expect(posthog_config).to be_nil
    expect(posthog_state_meta["content"]).to eq("off")
    expect(posthog_state_meta["data-turbo-track"]).to eq("reload")
    expect(response.headers["X-HCB-PostHog-State"]).to eq("off")
  end

  it "omits personalized tracking headers on publicly cacheable responses like donation JWKS" do
    admin = create(:user, :make_admin, sessions_reported: true)
    sign_in_with(create(:user_session, user: admin, expiration_at: 1.hour.from_now))

    get jwks_donations_path

    expect(response).to have_http_status(:ok)
    expect(response.headers["Cache-Control"]).to include("public")
    expect(response.headers["X-HCB-PostHog-State"]).to be_nil
    expect(response.headers["X-HCB-Route"]).to be_nil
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
    expect(posthog_state_meta["content"]).to eq("off")
    expect(posthog_state_meta["data-turbo-track"]).to eq("reload")
    expect(response.headers["X-HCB-PostHog-State"]).to eq("off")
  end

  it "renders config and X-HCB-Route in the admin layout for an opted-in admin and omits it when opted out" do
    opted_in_admin = create(:user, :make_admin, sessions_reported: true)
    sign_in_with(create(:user_session, user: opted_in_admin, expiration_at: 1.hour.from_now))

    get admin_w9s_path

    expect(response).to have_http_status(:ok)
    expect(posthog_config.dig("user", "id")).to eq(opted_in_admin.public_id)
    expect(posthog_config.dig("user", "admin")).to be true
    expect(posthog_config["page"]).to eq(
      "controller"  => "admin/w9s",
      "action"      => "index",
      "method"      => "GET",
      "route"       => "/admin/w9s",
      "viewer_role" => "admin"
    )
    expect(JSON.parse(response.headers["X-HCB-Route"])).to eq(posthog_config["page"])

    opted_out_admin = create(:user, :make_admin, sessions_reported: false)
    sign_in_with(create(:user_session, user: opted_out_admin, expiration_at: 1.hour.from_now))

    get admin_w9s_path

    expect(response).to have_http_status(:ok)
    expect(posthog_config).to be_nil
    expect(response.headers["X-HCB-Route"]).to be_nil
  end

  it "emits parameterized route templates without raw IDs" do
    user = create(:user, sessions_reported: true)
    admin = create(:user, :make_admin, sessions_reported: true)
    sign_in_with(create(:user_session, user: admin, expiration_at: 1.hour.from_now))

    get admin_user_path(user)

    expect(response).to have_http_status(:ok)
    expect(posthog_config["page"]).to eq(
      "controller"  => "users",
      "action"      => "edit_admin",
      "method"      => "GET",
      "route"       => "/users/:id/admin",
      "viewer_role" => "admin"
    )
    expect(posthog_config["page"]["route"]).not_to include(user.id.to_s)
  end

  it "carries a redirecting staff mutation across its redirect via completedAction with a one-shot id" do
    admin = create(:user, :make_admin, sessions_reported: true)
    sign_in_with(create(:user_session, user: admin, expiration_at: 1.hour.from_now))

    post toggle_admin_activities_path, headers: { "HTTP_REFERER" => "http://www.example.com#{admin_w9s_path}" }

    expect(response).to have_http_status(:found)
    expect(JSON.parse(response.headers["X-HCB-Route"])).to eq(
      "controller"  => "my",
      "action"      => "toggle_admin_activities",
      "method"      => "POST",
      "route"       => "/my/toggle_admin_activities",
      "viewer_role" => "admin"
    )
    expect(flash.to_h).not_to have_key("_posthog_admin_action")

    # A Turbo Frame fetch must not consume completedAction before the next page load.
    get nav_admin_index_path, headers: { "Turbo-Frame" => "admin_nav" }
    expect(JSON.parse(response.headers["X-HCB-Route"])).to include(
      "controller" => "admin",
      "action"     => "nav",
      "method"     => "GET"
    )

    # An unrelated full-page route must not consume a completedAction bound to my_activities_path.
    get admin_legal_entities_path
    expect(posthog_config["completedAction"]).to be_nil

    get my_activities_path

    expect(posthog_config["completedAction"]).to include(
      "controller"  => "my",
      "action"      => "toggle_admin_activities",
      "method"      => "POST",
      "route"       => "/my/toggle_admin_activities",
      "viewer_role" => "admin"
    )
    expect(posthog_config["completedAction"]["id"]).to be_present
    expect(posthog_config["completedAction"]).not_to have_key("actor_id")
    expect(posthog_config["completedAction"]).not_to have_key("redirect_path")

    # Consumed once so subsequent page loads do not replay the mutation.
    get my_activities_path

    expect(posthog_config["completedAction"]).to be_nil
  end

  it "does not stash completedAction when a redirecting mutation happens inside a Turbo Frame" do
    admin = create(:user, :make_admin, sessions_reported: true)
    sign_in_with(create(:user_session, user: admin, expiration_at: 1.hour.from_now))

    post toggle_admin_activities_path, headers: { "Turbo-Frame" => "admin_nav" }

    expect(response).to have_http_status(:found)

    get my_activities_path

    expect(posthog_config["completedAction"]).to be_nil
  end

  it "expires stale completedAction and drops it if the signed-in actor changes" do
    admin = create(:user, :make_admin, sessions_reported: true)
    other_admin = create(:user, :make_admin, sessions_reported: true)
    sign_in_with(create(:user_session, user: admin, expiration_at: 1.hour.from_now))

    post toggle_admin_activities_path
    expect(response).to have_http_status(:found)

    # Actor switch must drop the previous admin's pending completedAction.
    sign_in_with(create(:user_session, user: other_admin, expiration_at: 1.hour.from_now))
    get my_activities_path
    expect(posthog_config["completedAction"]).to be_nil

    # Expired completedAction must not fire after the 30s TTL.
    sign_in_with(create(:user_session, user: admin, expiration_at: 1.hour.from_now))
    post toggle_admin_activities_path
    expect(response).to have_http_status(:found)

    travel 31.seconds do
      get my_activities_path
      expect(posthog_config["completedAction"]).to be_nil
    end
  end
end
