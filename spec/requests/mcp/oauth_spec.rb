# frozen_string_literal: true

require "rails_helper"

RSpec.describe "HCB MCP OAuth", type: :request do
  let(:user) { create(:user) }
  let(:code_verifier) { SecureRandom.urlsafe_base64(48) }
  let(:code_challenge) { Base64.urlsafe_encode64(Digest::SHA256.digest(code_verifier), padding: false) }

  before { enable_mcp(user) }

  def sign_in_as(user)
    user_session = create(:user_session, user:, verified: true, expiration_at: 1.hour.from_now)
    allow_any_instance_of(SessionsHelper).to receive(:find_current_session).and_return(user_session)
  end

  def authorize_params(application, **overrides)
    {
      client_id: application.uid,
      redirect_uri: application.redirect_uri.split.first,
      response_type: "code",
      scope: HcbMcp::SCOPES.join(" "),
      state: "xyz",
      code_challenge:,
      code_challenge_method: "S256",
      resource: HcbMcp.resource_url,
    }.merge(overrides)
  end

  it "registers every MCP scope with Doorkeeper" do
    expect(Doorkeeper.config.scopes.to_a).to include(*HcbMcp::SCOPES)
  end

  describe "discovery" do
    it "serves the protected resource metadata" do
      get "/.well-known/oauth-protected-resource/mcp"

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body).to include(
        "resource"              => HcbMcp.resource_url,
        "authorization_servers" => [HcbMcp.issuer],
        "scopes_supported"      => HcbMcp::SCOPES,
      )
      expect(response.headers["Access-Control-Allow-Origin"]).to eq("*")
    end

    it "serves the authorization server metadata" do
      get "/.well-known/oauth-authorization-server"

      expect(response.parsed_body).to include(
        "issuer"                                => HcbMcp.issuer,
        "authorization_endpoint"                => "#{HcbMcp.base_url}/api/v4/oauth/authorize",
        "registration_endpoint"                 => "#{HcbMcp.base_url}/api/v4/oauth/register",
        "code_challenge_methods_supported"      => ["S256"],
        "client_id_metadata_document_supported" => true,
      )
    end

    it "is hidden until the MCP server launches" do
      Flipper.disable(HcbMcp::FLAG)
      Flipper.disable_actor(HcbMcp::FLAG, user)

      get "/.well-known/oauth-protected-resource/mcp"

      expect(response).to have_http_status(:not_found)
    end
  end

  describe "dynamic client registration" do
    def register(metadata)
      post "/api/v4/oauth/register", params: metadata.to_json, headers: { "Content-Type" => "application/json" }
    end

    it "registers a public MCP client" do
      register(client_name: "Claude", redirect_uris: ["https://claude.ai/api/mcp/auth_callback"], token_endpoint_auth_method: "none")

      expect(response).to have_http_status(:created)
      application = Doorkeeper::Application.find_by!(uid: response.parsed_body["client_id"])
      expect(application).to have_attributes(name: "Claude", mcp_client: true, registration_type: "dcr", confidential: false, trusted: false, owner: nil)
      expect(application.scopes.to_a).to match_array(HcbMcp::SCOPES)
      expect(response.parsed_body).not_to have_key("client_secret")
    end

    it "allows loopback redirects for apps on the user's computer" do
      register(client_name: "Claude Code", redirect_uris: ["http://localhost:53682/callback"], token_endpoint_auth_method: "none")

      expect(response).to have_http_status(:created)
    end

    it "rejects insecure and dangerous redirect URIs" do
      register(client_name: "Bad", redirect_uris: ["http://example.com/callback"])
      expect(response.parsed_body["error"]).to eq("invalid_redirect_uri")

      register(client_name: "Bad", redirect_uris: ["javascript:alert(1)"])
      expect(response.parsed_body["error"]).to eq("invalid_redirect_uri")
    end

    it "rejects malformed metadata" do
      post "/api/v4/oauth/register", params: "nope", headers: { "Content-Type" => "application/json" }

      expect(response).to have_http_status(:bad_request)
      expect(response.parsed_body["error"]).to eq("invalid_client_metadata")
    end

    it "keeps MCP clients out of the admin app list" do
      register(client_name: "Claude", redirect_uris: ["https://claude.ai/api/mcp/auth_callback"], token_endpoint_auth_method: "none")
      sign_in_as(create(:user, :make_admin))

      Doorkeeper::Application.create!(name: "Hand-issued app", redirect_uri: "https://example.com/callback", owner: create(:user))

      get "/api/v4/oauth/applications"

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("Hand-issued app")
      expect(response.body).not_to include(Doorkeeper::Application.mcp_clients.sole.uid)
    end
  end

  describe "authorization" do
    let(:application) { create_mcp_application }

    before { sign_in_as(user) }

    it "shows the AI assistant consent screen" do
      get "/api/v4/oauth/authorize", params: authorize_params(application)

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("It will be able to", "It won't be able to", "Upload receipts to your transactions and Receipt Bin")
      expect(response.body).to include("Move money, send transfers, or issue or change cards")
    end

    it "issues a token for the MCP server through the whole flow" do
      post "/api/v4/oauth/authorize", params: authorize_params(application)

      expect(response).to have_http_status(:redirect)
      redirect = URI.parse(response.location)
      expect(redirect.to_s).to start_with(application.redirect_uri)
      code = Rack::Utils.parse_query(redirect.query).fetch("code")

      post "/api/v4/oauth/token", params: {
        grant_type: "authorization_code",
        code:,
        client_id: application.uid,
        redirect_uri: application.redirect_uri,
        code_verifier:,
      }

      expect(response).to have_http_status(:ok)
      access_token = response.parsed_body.fetch("access_token")
      expect(response.parsed_body["refresh_token"]).to be_present
      expect(response.parsed_body["scope"].split).to match_array(HcbMcp::SCOPES)

      result = mcp_call_tool("whoami", token: access_token)
      expect(result.dig("structuredContent", "id")).to eq(user.public_id)
    end

    it "caps the scopes an AI assistant gets" do
      post "/api/v4/oauth/authorize", params: authorize_params(application, scope: "read write admin:write receipts:read")

      code = Rack::Utils.parse_query(URI.parse(response.location).query).fetch("code")
      expect(Doorkeeper::AccessGrant.find_by!(token: code).scopes.to_a).to contain_exactly("restricted", "receipts:read")
    end

    it "requires PKCE with S256" do
      get "/api/v4/oauth/authorize", params: authorize_params(application, code_challenge: nil, code_challenge_method: nil)
      expect(response).to have_http_status(:bad_request)
      expect(response.body).to include("must use PKCE")

      get "/api/v4/oauth/authorize", params: authorize_params(application, code_challenge_method: "plain")
      expect(response).to have_http_status(:bad_request)
    end

    it "rejects tokens for other resources" do
      get "/api/v4/oauth/authorize", params: authorize_params(application, resource: "https://evil.example/mcp")

      expect(response).to have_http_status(:bad_request)
      expect(response.body).to include("doesn&#39;t serve")
    end

    it "is unavailable to users without access to the MCP server" do
      Flipper.disable_actor(HcbMcp::FLAG, user)

      expect {
        post "/api/v4/oauth/authorize", params: authorize_params(application)
      }.not_to change(Doorkeeper::AccessGrant, :count)
      expect(response).to have_http_status(:forbidden)
    end

    it "leaves other apps alone" do
      other = Doorkeeper::Application.create!(name: "Some app", redirect_uri: "https://example.com/callback", owner: create(:user), scopes: "read")

      get "/api/v4/oauth/authorize", params: { client_id: other.uid, redirect_uri: other.redirect_uri, response_type: "code", scope: "read" }

      expect(response).to have_http_status(:ok)
      expect(response.body).not_to include("It won't be able to")
    end

    describe "with a Client ID Metadata Document" do
      let(:client_id) { "https://claude.ai/oauth/mcp-client-metadata.json" }
      let(:metadata) do
        {
          client_id:,
          client_name: "Claude",
          client_uri: "https://claude.ai",
          redirect_uris: ["https://claude.ai/api/mcp/auth_callback"],
          token_endpoint_auth_method: "none",
        }
      end

      def stub_metadata(body, status: 200)
        response = instance_double(Net::HTTPResponse, code: status.to_s)
        allow(response).to receive(:is_a?) { |klass| status == 200 ? klass == Net::HTTPSuccess || klass >= Net::HTTPResponse : false }
        allow(response).to receive(:read_body).and_yield(body)
        allow(SsrfFilter).to receive(:get) do |*, **, &block|
          block.call(response)
          response
        end
      end

      it "fetches the client's metadata and shows its consent screen" do
        stub_metadata(metadata.to_json)

        get "/api/v4/oauth/authorize", params: {
          client_id:, redirect_uri: metadata[:redirect_uris].first, response_type: "code",
          code_challenge:, code_challenge_method: "S256", resource: HcbMcp.resource_url,
        }

        expect(response).to have_http_status(:ok)
        expect(Doorkeeper::Application.find_by!(uid: client_id)).to have_attributes(name: "Claude", registration_type: "cimd", mcp_client: true)
        expect(response.body).to include("claude.ai")
        expect(SsrfFilter).to have_received(:get).with(client_id, hash_including(scheme_whitelist: %w[https], max_redirects: 0))
      end

      it "rejects documents that don't vouch for their own URL" do
        stub_metadata(metadata.merge(client_id: "https://evil.example/metadata.json").to_json)

        get "/api/v4/oauth/authorize", params: authorize_params(Struct.new(:uid, :redirect_uri).new(client_id, metadata[:redirect_uris].first))

        expect(response).to have_http_status(:bad_request)
        expect(Doorkeeper::Application.find_by(uid: client_id)).to be_nil
      end

      it "refuses to fetch from private addresses" do
        allow(SsrfFilter).to receive(:get).and_raise(SsrfFilter::PrivateIPAddress)

        get "/api/v4/oauth/authorize", params: authorize_params(Struct.new(:uid, :redirect_uri).new("https://internal.example/client.json", "https://internal.example/callback"))

        expect(response).to have_http_status(:bad_request)
        expect(response.body).to include("couldn&#39;t be fetched")
      end
    end
  end
end
