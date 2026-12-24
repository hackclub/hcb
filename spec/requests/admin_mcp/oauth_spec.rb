# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Admin MCP OAuth", type: :request do
  let(:user) { create(:user, :make_admin) }
  let(:application) { McpService::OauthApplication.find_or_create! }
  let(:redirect_uri) { "http://localhost:61123/callback" }
  let(:resource) { "http://www.example.com/admin/mcp" }
  let(:verifier) { SecureRandom.urlsafe_base64(48) }
  let(:challenge) { Base64.urlsafe_encode64(Digest::SHA256.digest(verifier), padding: false) }

  before { allow(User).to receive(:system_user).and_return(user) }

  def sign_in
    session = create(:user_session, user:, expiration_at: 1.hour.from_now)
    allow_any_instance_of(SessionsHelper).to receive(:find_current_session).and_return(session)
  end

  def rpc(path, token, method, params = {})
    post path, params: { jsonrpc: "2.0", id: 1, method:, params: }.to_json, headers: {
      "Content-Type" => "application/json", "Accept" => "application/json, text/event-stream", "Authorization" => "Bearer #{token}",
    }
  end

  def issue_token(scope:, **options)
    ApiToken.create!(user:, application:, scopes: scope, expires_in: 3600, **options)
  end

  it "issues and refreshes an Admin MCP credential through discovered OAuth endpoints" do
    get "/.well-known/oauth-authorization-server"
    metadata = response.parsed_body
    expect(metadata.fetch("scopes_supported")).to contain_exactly("mcp", "admin_mcp")
    post metadata.fetch("registration_endpoint"), params: { redirect_uris: [redirect_uri], scope: "admin_mcp" }, as: :json
    expect(response).to have_http_status(:created)
    client_id = response.parsed_body.fetch("client_id")
    sign_in
    fields = { client_id:, redirect_uri:, response_type: "code", scope: "admin_mcp", code_challenge: challenge, code_challenge_method: "S256", resource: }

    get metadata.fetch("authorization_endpoint"), params: fields
    expect(response.body).to include("staff data you can access", "separate approval")
    post metadata.fetch("authorization_endpoint"), params: fields.merge(resource: "http://www.example.com/mcp")
    expect(Rack::Utils.parse_query(URI.parse(response.location).query)).to include("error" => "invalid_target")
    post metadata.fetch("authorization_endpoint"), params: fields
    code = Rack::Utils.parse_query(URI.parse(response.location).query).fetch("code")
    token_params = { grant_type: "authorization_code", code:, client_id:, redirect_uri:, code_verifier: verifier }
    post metadata.fetch("token_endpoint"), params: token_params.merge(resource: "http://www.example.com/mcp")
    expect(response.parsed_body).to include("error" => "invalid_target")
    post metadata.fetch("token_endpoint"), params: token_params.merge(resource:)
    expect(response.parsed_body).to include("scope" => "admin_mcp")
    issued = response.parsed_body
    rpc("/admin/mcp", issued.fetch("access_token"), "initialize", protocolVersion: "2025-06-18", capabilities: {}, clientInfo: { name: "spec", version: "1" })
    expect(response).to have_http_status(:ok)
    expect(response.parsed_body.dig("result", "serverInfo", "name")).to eq("hcb-admin")
    connection = AdminMcp::Connection.find_by!(user:, oauth_application: application)
    connection.update!(pretend_is_not_admin: true, action_permissions: { "add_internal_comment" => "block" }, scoped_records: { event_ids: [] })

    refresh = { grant_type: "refresh_token", refresh_token: issued.fetch("refresh_token"), client_id:, resource: }
    post metadata.fetch("token_endpoint"), params: refresh
    refreshed = response.parsed_body
    rpc("/admin/mcp", refreshed.fetch("access_token"), "tools/list")
    expect(response.parsed_body.dig("result", "tools").pluck("name")).to include("whoami")
    rpc("/admin/mcp", refreshed.fetch("access_token"), "tools/call", name: "whoami")
    expect(response.parsed_body.dig("result", "structuredContent")).to include("staff_read" => false, "staff_write" => false)
    expect(AdminMcp::Connection.where(user:, oauth_application: application).sole).to eq(connection)
    rpc("/admin/mcp", refreshed.fetch("access_token"), "resources/subscribe", uri: "hcb://metrics/summary")
    expect(response.parsed_body).to include("result" => {})

    post admin_mcp_disconnect_connection_path(connection)
    expect(response).to have_http_status(:see_other)
    expect(connection.resource_subscriptions).to be_empty
    expect(ApiToken.by_token(refreshed.fetch("access_token"))).to be_revoked
    rpc("/admin/mcp", refreshed.fetch("access_token"), "tools/list")
    expect(response).to have_http_status(:unauthorized)
    post metadata.fetch("token_endpoint"), params: refresh.merge(refresh_token: refreshed.fetch("refresh_token"))
    expect(response.parsed_body).to include("error" => "invalid_grant")
  end

  it "only grants the admin scope through the MCP consent flow" do
    other = Doorkeeper::Application.create!(name: "CLI", redirect_uri:, owner: user, confidential: false)
    post "/api/v4/oauth/authorize_device", params: { client_id: other.uid, scope: "admin_mcp" }
    expect(response.parsed_body).to include("error" => "invalid_scope")
    confidential = Doorkeeper::Application.create!(name: "Server", redirect_uri:, owner: user)
    post "/api/v4/oauth/token", params: { grant_type: "client_credentials", client_id: confidential.uid, client_secret: confidential.secret, scope: "admin_mcp" }
    expect(response.parsed_body).to include("error" => "invalid_grant")
    sign_in
    post "/api/v4/oauth/authorize", params: { client_id: other.uid, redirect_uri:, response_type: "code", scope: "admin_mcp" }
    expect(Rack::Utils.parse_query(URI.parse(response.location).query)).to include("error" => "invalid_target")
  end

  it "ends an already-open SSE response on the first poll after disconnect" do
    oauth = issue_token(scope: "admin_mcp")
    rpc("/admin/mcp", oauth.token, "resources/subscribe", uri: "hcb://metrics/summary")
    expect(response.parsed_body).to include("result" => {})
    connection = AdminMcp::Connection.find_by!(user:, oauth_application: application)
    stub_const("AdminMcpController::POLL_COUNT", 3)
    expect_any_instance_of(AdminMcpController).to(receive(:sleep).with(0.25).once { connection.disconnect! })

    get "/admin/mcp", headers: { "Accept" => "text/event-stream", "Authorization" => "Bearer #{oauth.token}" }
    expect(response).to have_http_status(:ok)
    expect(response.body).to eq("retry: 1000\n\n: keep-alive\n\n")
    expect(connection.resource_subscriptions).to be_empty
    expect(oauth.reload).to be_revoked
  end

  it "ends the stream without a heartbeat when disconnect happens during a snapshot" do
    oauth = issue_token(scope: "admin_mcp")
    rpc("/admin/mcp", oauth.token, "resources/subscribe", uri: "hcb://metrics/summary")
    expect(response.parsed_body).to include("result" => {})
    connection = AdminMcp::Connection.find_by!(user:, oauth_application: application)
    allow_any_instance_of(AdminMcp::ResourceSubscription).to receive(:changed?) do
      connection.disconnect!
      false
    end

    get "/admin/mcp", headers: { "Accept" => "text/event-stream", "Authorization" => "Bearer #{oauth.token}" }
    expect(response).to have_http_status(:ok)
    expect(response.body).to eq("retry: 1000\n\n")
  end

  it "does not accept credentials across resources" do
    admin = issue_token(scope: "admin_mcp read")
    customer = issue_token(scope: "mcp")
    rpc("/admin/mcp", customer.token, "tools/list")
    expect(response).to have_http_status(:unauthorized)
    rpc("/mcp", admin.token, "tools/list")
    expect(response).to have_http_status(:unauthorized)
    get "/api/v4/user", headers: { "Authorization" => "Bearer #{admin.token}" }
    expect(response).to have_http_status(:unauthorized)
    expect(AdminMcp::Connection.where(user:)).to be_empty
  end

  it "rejects expired and revoked credentials and credentials belonging to locked users" do
    expired = issue_token(scope: "admin_mcp", created_at: 2.hours.ago)
    revoked = issue_token(scope: "admin_mcp", revoked_at: 1.minute.ago)
    valid = issue_token(scope: "admin_mcp")
    [expired, revoked].each do |token|
      rpc("/admin/mcp", token.token, "tools/list")
      expect(response).to have_http_status(:unauthorized)
    end
    user.update!(locked_at: Time.current)
    rpc("/admin/mcp", valid.token, "tools/list")
    expect(response).to have_http_status(:unauthorized)
    expect(AdminMcp::Connection.where(user:)).to be_empty
  end
end
