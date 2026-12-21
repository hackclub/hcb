# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Connected AI apps on Security → Sessions", type: :request do
  let(:user) { create(:user) }
  let(:code_verifier) { SecureRandom.urlsafe_base64(48) }
  let(:code_challenge) { Base64.urlsafe_encode64(Digest::SHA256.digest(code_verifier), padding: false) }
  let(:browser_session) { create(:user_session, user:, device_info: "Firefox 133", os_info: "macOS 15") }

  # Where the AI app's servers are: Des Moines, nowhere near the user
  let(:server_ip) { "198.51.100.7" }
  let(:server_location) { double(latitude: 41.59, longitude: -93.62) }

  before do
    allow(User).to receive(:system_user).and_return(create(:user, email: User::SYSTEM_USER_EMAIL))
    McpService::OauthApplication.find_or_create!
    # Set directly so the factory doesn't geocode over the network
    browser_session.update_columns(ip: "203.0.113.5", latitude: 40.71, longitude: -74.01)
    allow_any_instance_of(SessionsHelper).to receive(:find_current_session).and_return(browser_session)
    allow(Geocoder).to receive(:search).and_return([server_location])
  end

  def connect(redirect_uri)
    post "/api/v4/oauth/authorize", params: {
      client_id: "hcb-mcp", redirect_uri:, response_type: "code", scope: "mcp", state: "xyz", code_challenge:, code_challenge_method: "S256"
    }
    code = Rack::Utils.parse_query(URI.parse(response.location).query).fetch("code")

    post "/api/v4/oauth/token", params: { grant_type: "authorization_code", code:, client_id: "hcb-mcp", redirect_uri:, code_verifier: },
                                headers: { "REMOTE_ADDR" => server_ip }
    response.parsed_body
  end

  def security_page
    get "/users/#{user.id}/security"
    expect(response).to have_http_status(:ok)
    response.body
  end

  it "remembers the browser session that approved the app, through refreshes" do
    tokens = connect("https://claude.ai/api/mcp/auth_callback")
    token = ApiToken.by_token(tokens["access_token"])

    expect(token.access_grant.user_session).to eq(browser_session)

    post "/api/v4/oauth/token", params: { grant_type: "refresh_token", refresh_token: tokens["refresh_token"], client_id: "hcb-mcp" }
    refreshed = ApiToken.by_token(response.parsed_body["access_token"])

    expect(refreshed.access_grant).to eq(token.access_grant)
  end

  it "shows where the user approved an app, not where its servers are" do
    connect("https://claude.ai/api/mcp/auth_callback")

    body = security_page
    expect(body).to include("Claude", "AI app", "203.0.113.5", "Approved in Firefox 133 on macOS 15", "latitude=40.71")
    expect(body).not_to include(server_ip, "latitude=41.59")
  end

  it "shows no map for an app on someone else's servers when we don't know where it was approved" do
    connect("https://chatgpt.com/connector_platform_oauth_redirect")
    Doorkeeper::AccessGrant.update_all(user_session_id: nil)

    body = security_page
    expect(body).to include("ChatGPT", "No location available", "record where you approved this app")
    expect(body).not_to include(server_ip, "latitude=41.59")
  end

  it "still shows where an app on the user's computer signed in from" do
    connect("http://localhost:61234/callback")
    Doorkeeper::AccessGrant.update_all(user_session_id: nil)

    body = security_page
    expect(body).to include("An app on your computer", server_ip, "latitude=41.59")
  end

  it "signs out only the older connections from an older connection's card" do
    connect("https://claude.ai/api/mcp/auth_callback")
    ApiToken.update_all(access_grant_id: nil) # as if connected before we recorded approvals
    connect("https://chatgpt.com/connector_platform_oauth_redirect")

    body = Nokogiri::HTML(security_page)
    expect(body.text).to include("We didn't record where you approved this app.", "Reconnect it", "Last signed in")
    expect(body.to_html).not_to include(server_ip, "latitude=41.59")

    delete body.at_css("a[href*='client=unknown']")["href"]
    expect(User::ConnectedApp.for(user).map(&:name)).to eq(["ChatGPT"])
  end

  it "takes its details from the newest approval, even when an older one refreshed since" do
    older = connect("https://claude.ai/api/mcp/auth_callback")
    ApiToken.by_token(older["access_token"]).update_columns(last_used_at: 1.hour.ago)
    travel 1.hour
    connect("https://claude.ai/api/mcp/auth_callback")
    newest = Doorkeeper::AccessGrant.order(:id).last
    travel 10.minutes
    post "/api/v4/oauth/token", params: { grant_type: "refresh_token", refresh_token: older["refresh_token"], client_id: "hcb-mcp" }

    app = User::ConnectedApp.for(user).sole
    expect(app.latest_grant).to eq(newest)
    expect(app.last_used_at).to be_present # carried over by the refresh
  end

  it "gives each AI app its own card and sign-out" do
    connect("https://claude.ai/api/mcp/auth_callback")
    connect("https://claude.ai/api/mcp/auth_callback")
    connect("https://chatgpt.com/connector_platform_oauth_redirect")

    body = security_page
    expect(body).to include("Approved 2 times", "ChatGPT")

    application = Doorkeeper::Application.find_by!(uid: "hcb-mcp")
    delete "/users/revoke/#{application.id}", params: { client: "claude" }

    remaining = User::ConnectedApp.for(user)
    expect(remaining.map(&:name)).to eq(["ChatGPT"])
  end
end
