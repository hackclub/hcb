# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Admin MCP OAuth and isolation", type: :request do
  let(:admin) { create(:user, :make_admin) }
  let(:auditor) { create(:user, :make_auditor) }
  let(:regular_user) { create(:user) }
  let(:code_verifier) { SecureRandom.urlsafe_base64(48) }
  let(:code_challenge) { Base64.urlsafe_encode64(Digest::SHA256.digest(code_verifier), padding: false) }
  let(:redirect_uri) { "http://localhost:61234/callback" }

  before { allow(User).to receive(:system_user).and_return(create(:user, email: User::SYSTEM_USER_EMAIL)) }

  def register(redirect_uris)
    post "/admin/mcp/oauth/register",
         params: { client_name: "Claude Code", redirect_uris: }.to_json,
         headers: { "Content-Type" => "application/json" }
    response.parsed_body
  end

  def sign_in(user)
    session = create(:user_session, user:, expiration_at: 1.hour.from_now)
    allow_any_instance_of(SessionsHelper).to receive(:find_current_session).and_return(session)
  end

  def authorize_params(overrides = {})
    {
      client_id: AdminMcpService::OauthApplication::UID,
      redirect_uri:,
      response_type: "code",
      scope: AdminMcpController::READ_SCOPE,
      state: "xyz",
      code_challenge:,
      code_challenge_method: "S256"
    }.merge(overrides)
  end

  def issue_code(params = authorize_params)
    post "/api/v4/oauth/authorize", params: params
    expect(response).to have_http_status(:redirect)
    Rack::Utils.parse_query(URI.parse(response.location).query).fetch("code")
  end

  def exchange(code, **extra)
    post "/api/v4/oauth/token", params: {
      grant_type: "authorization_code",
      code:,
      client_id: AdminMcpService::OauthApplication::UID,
      redirect_uri:,
      **extra
    }
    response.parsed_body
  end

  describe "discovery" do
    it "advertises /admin/mcp with its path-scoped authorization server and admin_mcp:read scope" do
      get "/.well-known/oauth-protected-resource/admin/mcp"

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body).to include(
        "resource"              => "http://www.example.com/admin/mcp",
        "authorization_servers" => ["http://www.example.com/admin/mcp"],
        "scopes_supported"      => ["admin_mcp:read"],
        "resource_name"         => "HCB Admin"
      )
    end

    it "describes the Admin MCP authorization server with authorization_code + PKCE only (no refresh_token)" do
      get "/.well-known/oauth-authorization-server/admin/mcp"

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body).to include(
        "issuer"                           => "http://www.example.com/admin/mcp",
        "authorization_endpoint"           => "http://www.example.com/api/v4/oauth/authorize",
        "token_endpoint"                   => "http://www.example.com/api/v4/oauth/token",
        "registration_endpoint"            => "http://www.example.com/admin/mcp/oauth/register",
        "scopes_supported"                 => ["admin_mcp:read"],
        "grant_types_supported"            => ["authorization_code"],
        "code_challenge_methods_supported" => ["S256"]
      )
    end
  end

  describe "registration" do
    it "hands out the dedicated hcb-admin-mcp app for loopback, allowlisted https hosts, and allowlisted desktop schemes" do
      first = register(["http://localhost:54321/callback"])
      second = register(["https://claude.ai/api/mcp/auth_callback", "cursor://anysphere.cursor-mcp/oauth/callback"])

      expect(response).to have_http_status(:created)
      expect([first["client_id"], second["client_id"]]).to all(eq("hcb-admin-mcp"))
      expect(first["grant_types"]).to eq(["authorization_code"])
      expect(Doorkeeper::Application.find_by!(uid: "hcb-admin-mcp")).to have_attributes(
        confidential: false,
        scopes: Doorkeeper::OAuth::Scopes.from_string("admin_mcp:read")
      )
    end

    it "rejects arbitrary https hosts and unallowlisted custom schemes" do
      [
        "https://evil.example/callback",
        "http://example.com/callback",
        "unknownapp://callback",
        "javascript:alert(1)",
        "https://claude.ai/cb#frag"
      ].each do |uri|
        body = register([uri])
        expect(response).to have_http_status(:bad_request), uri
        expect(body["error"]).to eq("invalid_redirect_uri")
      end
    end
  end

  describe "sign-in, scope enforcement, and token isolation" do
    before { AdminMcpService::OauthApplication.find_or_create! }

    it "shows the Admin MCP consent warning and issues an 8-hour token with no refresh token" do
      sign_in(auditor)

      get "/api/v4/oauth/authorize", params: authorize_params
      expect(response).to have_http_status(:ok)
      expect(response.body).to include("Connect an AI app to HCB Admin MCP?", "read-only SQL access", "admin_mcp:read", "8 hours")

      token_body = exchange(issue_code, code_verifier:)
      expect(token_body).to include("access_token", "scope" => "admin_mcp:read", "expires_in" => 8.hours.to_i)
      expect(token_body).not_to have_key("refresh_token")

      # Works on /admin/mcp
      post "/admin/mcp",
           params: { jsonrpc: "2.0", id: 1, method: "tools/list" }.to_json,
           headers: {
             "Content-Type"  => "application/json",
             "Accept"        => "application/json, text/event-stream",
             "Authorization" => "Bearer #{token_body["access_token"]}"
           }
      expect(response).to have_http_status(:ok)
      expect(response.parsed_body.dig("result", "tools").map { |t| t["name"] }).to contain_exactly("schema_overview", "describe_table", "sql")

      # Isolated from /mcp and /api/v4
      post "/mcp",
           params: { jsonrpc: "2.0", id: 1, method: "tools/list" }.to_json,
           headers: {
             "Content-Type"  => "application/json",
             "Accept"        => "application/json, text/event-stream",
             "Authorization" => "Bearer #{token_body["access_token"]}"
           }
      expect(response).to have_http_status(:unauthorized)

      get "/api/v4/user", headers: { "Authorization" => "Bearer #{token_body["access_token"]}" }
      expect(response).to have_http_status(:unauthorized)
    end

    it "blocks non-auditors and locked admins from authorizing" do
      sign_in(regular_user)
      post "/api/v4/oauth/authorize", params: authorize_params
      expect(Doorkeeper::AccessGrant.count).to eq(0)

      locked_admin = create(:user, :make_admin)
      sign_in(locked_admin)
      locked_admin.update!(locked_at: 1.minute.ago)
      post "/api/v4/oauth/authorize", params: authorize_params
      expect(Doorkeeper::AccessGrant.count).to eq(0)
    end

    it "blocks other OAuth apps from requesting admin_mcp:read and blocks hcb-admin-mcp from non-admin-mcp scopes" do
      other_app = Doorkeeper::Application.create!(name: "Other", redirect_uri:, confidential: false, owner: admin, scopes: "")
      user_mcp_app = McpService::OauthApplication.find_or_create!
      sign_in(admin)

      [other_app.uid, user_mcp_app.uid].each do |uid|
        post "/api/v4/oauth/authorize", params: authorize_params(client_id: uid, scope: "admin_mcp:read")
        expect(Doorkeeper::AccessGrant.count).to eq(0), "Expected #{uid} to be blocked from admin_mcp:read"
      end

      ["mcp", "admin:write", "admin_mcp:read mcp"].each do |bad_scope|
        post "/api/v4/oauth/authorize", params: authorize_params(scope: bad_scope)
        expect(Doorkeeper::AccessGrant.count).to eq(0), "Expected hcb-admin-mcp to be blocked from #{bad_scope}"
      end
    end

    it "enforces PKCE and re-verifies auditor status at code exchange" do
      sign_in(admin)

      # Grant without PKCE cannot be exchanged
      raw_grant = Doorkeeper::AccessGrant.create!(
        application: AdminMcpService::OauthApplication.find_or_create!,
        resource_owner_id: admin.id,
        expires_in: 600,
        redirect_uri:,
        scopes: "admin_mcp:read"
      )
      expect(exchange(raw_grant.token)["error"]).to eq("invalid_grant")

      # Revoking auditor access between authorize and token exchange blocks code exchange
      code = issue_code
      admin.update!(access_level: :user)
      expect(exchange(code, code_verifier:)["error"]).to eq("invalid_grant")
    end

    it "blocks refresh tokens, client_credentials, and device_code for hcb-admin-mcp" do
      app = AdminMcpService::OauthApplication.find_or_create!
      forged_token = create(:api_token, user: admin, application: app, scopes: "admin_mcp:read", refresh_token: "forged_refresh_123")

      post "/api/v4/oauth/token", params: { grant_type: "refresh_token", refresh_token: forged_token.refresh_token, client_id: app.uid }
      expect(response.parsed_body["error"]).to eq("invalid_grant")

      post "/api/v4/oauth/token", params: { grant_type: "client_credentials", client_id: app.uid }
      expect(response).not_to have_http_status(:ok)

      post "/api/v4/oauth/authorize_device", params: { client_id: app.uid, scope: "admin_mcp:read" }
      expect(response).not_to have_http_status(:ok)
    end

    it "rejects user /mcp tokens, console tokens without hcb-admin-mcp app, and revoked-auditor tokens on /admin/mcp" do
      app = AdminMcpService::OauthApplication.find_or_create!
      other_app = Doorkeeper::Application.create!(name: "Other", redirect_uri:, confidential: false, owner: admin, scopes: "")

      [
        create(:api_token, user: admin, application: McpService::OauthApplication.find_or_create!, scopes: "mcp"),
        create(:api_token, user: admin, application: nil, scopes: "admin_mcp:read"),
        create(:api_token, user: admin, application: other_app, scopes: "admin_mcp:read"),
        create(:api_token, user: regular_user, application: app, scopes: "admin_mcp:read"),
        create(:api_token, user: create(:user, :make_admin, locked_at: 1.minute.ago), application: app, scopes: "admin_mcp:read")
      ].each do |tok|
        post "/admin/mcp",
             params: { jsonrpc: "2.0", id: 1, method: "tools/list" }.to_json,
             headers: {
               "Content-Type"  => "application/json",
               "Accept"        => "application/json, text/event-stream",
               "Authorization" => "Bearer #{tok.token}"
             }
        expect(response).to have_http_status(:unauthorized)
        expect(response.headers["WWW-Authenticate"]).to include("/.well-known/oauth-protected-resource/admin/mcp")
      end
    end
  end
end
