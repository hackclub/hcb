# frozen_string_literal: true

require "rails_helper"

RSpec.describe "MCP sign-in", type: :request do
  let(:user) { create(:user) }
  let(:code_verifier) { SecureRandom.urlsafe_base64(48) }
  let(:code_challenge) { Base64.urlsafe_encode64(Digest::SHA256.digest(code_verifier), padding: false) }

  before { allow(User).to receive(:system_user).and_return(create(:user, email: User::SYSTEM_USER_EMAIL)) }

  def register(redirect_uris)
    post "/mcp/oauth/register", params: { client_name: "Claude Code", redirect_uris: }.to_json, headers: { "Content-Type" => "application/json" }
    response.parsed_body
  end

  def sign_in(user)
    session = create(:user_session, user:, expiration_at: 1.hour.from_now)
    allow_any_instance_of(SessionsHelper).to receive(:find_current_session).and_return(session)
  end

  describe "discovery" do
    it "points clients from /mcp to HCB's authorization server" do
      get "/.well-known/oauth-protected-resource/mcp"

      expect(response.parsed_body).to include("resource" => "http://www.example.com/mcp", "authorization_servers" => ["http://www.example.com"], "scopes_supported" => ["mcp"])
    end

    it "describes the authorization server" do
      get "/.well-known/oauth-authorization-server"

      expect(response.parsed_body).to include(
        "issuer"                           => "http://www.example.com",
        "authorization_endpoint"           => "http://www.example.com/api/v4/oauth/authorize",
        "token_endpoint"                   => "http://www.example.com/api/v4/oauth/token",
        "registration_endpoint"            => "http://www.example.com/mcp/oauth/register",
        "code_challenge_methods_supported" => ["S256"]
      )
    end
  end

  describe "registration" do
    it "hands every client the one shared application" do
      first = register(["http://localhost:54321/callback"])
      second = register(["http://127.0.0.1:8080/oauth/callback", "https://claude.ai/api/mcp/auth_callback"])

      expect(response).to have_http_status(:created)
      expect([first["client_id"], second["client_id"]]).to all(eq("hcb-mcp"))
      expect(Doorkeeper::Application.count).to eq(1)
      expect(Doorkeeper::Application.sole).to have_attributes(confidential: false, scopes: Doorkeeper::OAuth::Scopes.from_string("mcp"))
      # Loopback callbacks are kept without their port
      expect(Doorkeeper::Application.sole.redirect_uri.split).to contain_exactly(
        *McpService::OauthApplication::HOSTED_REDIRECT_URIS, "http://localhost/callback", "http://127.0.0.1/oauth/callback"
      )
    end

    it "refuses callbacks that aren't on this computer or a known client" do
      body = register(["https://evil.example/callback"])

      expect(response).to have_http_status(:bad_request)
      expect(body["error"]).to eq("invalid_redirect_uri")
      expect(Doorkeeper::Application.count).to eq(0)
    end
  end

  describe "signing in" do
    let(:redirect_uri) { "http://localhost:61234/callback" }
    let(:authorize_params) do
      { client_id: "hcb-mcp", redirect_uri:, response_type: "code", scope: "mcp", state: "xyz", code_challenge:, code_challenge_method: "S256" }
    end

    before do
      register(["http://localhost:54321/callback"]) # clients pick a new port each time
      sign_in(user)
    end

    def authorization_code(params = authorize_params)
      post "/api/v4/oauth/authorize", params: params
      expect(response).to have_http_status(:redirect)
      Rack::Utils.parse_query(URI.parse(response.location).query).fetch("code")
    end

    def exchange(code, **extra)
      post "/api/v4/oauth/token", params: { grant_type: "authorization_code", code:, client_id: "hcb-mcp", redirect_uri:, **extra }
      response.parsed_body
    end

    it "shows where the user is being sent back to" do
      get "/api/v4/oauth/authorize", params: authorize_params

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("Connect an AI app to your HCB account?", "an app on this computer")
    end

    it "issues a token that works on /mcp" do
      token = exchange(authorization_code, code_verifier:)

      expect(token).to include("access_token", "refresh_token", "scope" => "mcp")

      post "/mcp", params: { jsonrpc: "2.0", id: 1, method: "tools/list" }.to_json,
                   headers: { "Content-Type" => "application/json", "Accept" => "application/json, text/event-stream", "Authorization" => "Bearer #{token["access_token"]}" }
      expect(response).to have_http_status(:ok)
      expect(response.parsed_body.dig("result", "tools")).to be_present
    end

    it "requires PKCE" do
      code = authorization_code(authorize_params.except(:code_challenge, :code_challenge_method))

      expect(exchange(code)["error"]).to eq("invalid_grant")
      expect(ApiToken.count).to eq(0)
    end
  end
end
