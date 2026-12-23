# frozen_string_literal: true

require "rails_helper"

RSpec.describe "MCP sign-in", type: :request do
  let_it_be(:user) { create(:user) }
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
    it "hands every client the one shared application, storing nothing" do
      first = register(["http://localhost:54321/callback"])
      second = register(["https://some-new-client.example/oauth/callback", "cursor://anysphere.cursor-mcp/oauth/callback"])

      expect(response).to have_http_status(:created)
      expect([first["client_id"], second["client_id"]]).to all(eq("hcb-mcp"))
      expect(Doorkeeper::Application.count).to eq(1)
      expect(Doorkeeper::Application.sole).to have_attributes(confidential: false, scopes: Doorkeeper::OAuth::Scopes.from_string("mcp admin_mcp"))
    end

    it "refuses callbacks that aren't https, loopback, or an app's own scheme" do
      ["http://example.com/callback", "javascript:alert(1)", "data:text/html,hi", "https://example.com/callback#fragment"].each do |uri|
        body = register([uri])

        expect(response).to have_http_status(:bad_request), uri
        expect(body["error"]).to eq("invalid_redirect_uri")
      end
    end

    it "refuses blocked hosts" do
      stub_const("McpService::OauthApplication::BLOCKED_REDIRECT_HOSTS", ["evil.example"])

      register(["https://evil.example/callback"])

      expect(response).to have_http_status(:bad_request)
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

    it "takes callbacks that were never registered, saying where the user is sent" do
      get "/api/v4/oauth/authorize", params: authorize_params.merge(redirect_uri: "https://some-new-client.example/callback")

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("some-new-client.example", "Only connect if you started this there and trust it")
    end

    it "refuses callbacks that aren't allowed" do
      post "/api/v4/oauth/authorize", params: authorize_params.merge(redirect_uri: "http://example.com/callback")

      expect(response).not_to have_http_status(:redirect)
      expect(Doorkeeper::AccessGrant.count).to eq(0)
    end

    it "issues a token that works on /mcp" do
      token = exchange(authorization_code, code_verifier:)

      expect(token).to include("access_token", "refresh_token", "scope" => "mcp")

      post "/mcp", params: { jsonrpc: "2.0", id: 1, method: "tools/list" }.to_json,
                   headers: { "Content-Type" => "application/json", "Accept" => "application/json, text/event-stream", "Authorization" => "Bearer #{token["access_token"]}" }
      expect(response).to have_http_status(:ok)
      expect(response.parsed_body.dig("result", "tools")).to be_present
    end

    def authorize_error(params)
      post "/api/v4/oauth/authorize", params: params
      expect(response).to have_http_status(:redirect)
      Rack::Utils.parse_query(URI.parse(response.location).query)
    end

    it "requires PKCE with S256 before the user approves" do
      [authorize_params.except(:code_challenge, :code_challenge_method), authorize_params.merge(code_challenge: code_verifier, code_challenge_method: "plain")].each do |params|
        get "/api/v4/oauth/authorize", params: params
        expect(response.body).not_to include("Connect an AI app to your HCB account?")

        expect(authorize_error(params)).to include("error" => "invalid_request", "error_description" => "AI assistants must sign in with PKCE, using the S256 method.")
      end

      expect(Doorkeeper::AccessGrant.count).to eq(0)
    end

    it "still refuses a code without PKCE at the token step" do
      grant = Doorkeeper::AccessGrant.create!(
        application: Doorkeeper::Application.find_by!(uid: "hcb-mcp"), resource_owner_id: user.id, token: SecureRandom.hex,
        expires_in: 600, redirect_uri:, scopes: "mcp"
      )

      expect(exchange(grant.token)["error"]).to eq("invalid_grant")
      expect(ApiToken.count).to eq(0)
    end

    describe "naming the server (RFC 8707)" do
      it "issues tokens for HCB's MCP server, however its address is written" do
        ["http://www.example.com/mcp", "http://WWW.example.com/mcp/", "http://www.example.com:80/mcp"].each do |resource|
          token = exchange(authorization_code(authorize_params.merge(resource:)), code_verifier:, resource:)

          expect(token).to include("access_token"), resource
        end
      end

      it "still signs in clients that don't name a server" do
        expect(exchange(authorization_code, code_verifier:)).to include("access_token")
      end

      it "refuses to sign in for another server" do
        ["https://evil.example/mcp", "http://www.example.com/api/v4", "http://www.example.com/mcp?x=1", "not a url"].each do |resource|
          expect(authorize_error(authorize_params.merge(resource:))).to include("error" => "invalid_target"), resource
        end

        expect(authorize_error(authorize_params.merge(resource: ["http://www.example.com/mcp", "https://evil.example/mcp"]))).to include("error" => "invalid_target")
        expect(Doorkeeper::AccessGrant.count).to eq(0)
      end

      it "refuses a token for another server" do
        body = exchange(authorization_code, code_verifier:, resource: "https://evil.example/mcp")

        expect(response).to have_http_status(:bad_request)
        expect(body["error"]).to eq("invalid_target")
        expect(ApiToken.count).to eq(0)
      end

      it "checks refreshes too" do
        token = exchange(authorization_code, code_verifier:)

        post "/api/v4/oauth/token", params: { grant_type: "refresh_token", refresh_token: token["refresh_token"], client_id: "hcb-mcp", resource: "https://evil.example/mcp" }
        expect(response.parsed_body["error"]).to eq("invalid_target")

        post "/api/v4/oauth/token", params: { grant_type: "refresh_token", refresh_token: token["refresh_token"], client_id: "hcb-mcp", resource: "http://www.example.com/mcp" }
        expect(response.parsed_body).to include("access_token")
      end
    end
  end

  describe "other applications" do
    let(:application) { Doorkeeper::Application.create!(name: "Some app", redirect_uri: "https://app.example/callback", scopes: "read", confidential: false, owner: user) }

    before { sign_in(user) }

    it "keep signing in without naming a server or using S256" do
      post "/api/v4/oauth/authorize", params: {
        client_id: application.uid, redirect_uri: application.redirect_uri, response_type: "code", scope: "read",
        code_challenge: "plain-challenge", code_challenge_method: "plain", resource: "https://anything.example"
      }

      expect(response).to have_http_status(:redirect)
      expect(Rack::Utils.parse_query(URI.parse(response.location).query)).to include("code")
    end
  end
end
