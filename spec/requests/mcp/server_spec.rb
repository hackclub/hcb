# frozen_string_literal: true

require "rails_helper"

RSpec.describe "HCB MCP server", type: :request do
  let(:user) { create(:user, full_name: "Orpheus Dinosaur") }
  let(:token) { create_mcp_token(user:) }

  before { enable_mcp(user) }

  describe "authentication" do
    it "challenges requests without a token with the protected resource metadata URL" do
      mcp_request("tools/list")

      expect(response).to have_http_status(:unauthorized)
      expect(response.headers["WWW-Authenticate"]).to include(%(resource_metadata="#{HcbMcp.base_url}/.well-known/oauth-protected-resource/mcp"))
    end

    it "rejects v4 API tokens" do
      application = Doorkeeper::Application.create!(name: "Some app", redirect_uri: "https://example.com/callback", owner: create(:user))
      api_token = create(:api_token, user:, application:, expires_in: 2.hours)

      mcp_request("tools/list", token: api_token.token)

      expect(response).to have_http_status(:unauthorized)
      expect(response.headers["WWW-Authenticate"]).to include("not issued for the HCB MCP server")
    end

    it "rejects revoked tokens" do
      token.revoke

      mcp_request("tools/list", token: token.token)

      expect(response).to have_http_status(:unauthorized)
    end

    it "rejects tokens of users without access to the MCP server" do
      Flipper.disable_actor(HcbMcp::FLAG, user)

      mcp_request("tools/list", token: token.token)

      expect(response).to have_http_status(:unauthorized)
    end

    it "rejects tokens of locked users" do
      user.lock!

      mcp_request("tools/list", token: token.token)

      expect(response).to have_http_status(:unauthorized)
    end

    it "keeps MCP tokens out of the v4 API" do
      get "/api/v4/user", headers: { "Authorization" => "Bearer #{token.token}" }

      expect(response).to have_http_status(:unauthorized)
    end
  end

  describe "2026-07-28 stateless lifecycle" do
    it "answers server/discover" do
      message = mcp_request("server/discover", token: token.token)

      expect(message.dig("result", "supportedVersions")).to include(McpSupport::MODERN_VERSION)
      expect(message.dig("result", "instructions")).to include("Receipt workflow")
    end

    it "lists the receipt tools" do
      message = mcp_request("tools/list", token: token.token)

      expect(message.dig("result", "tools").pluck("name")).to contain_exactly(
        "whoami", "list_organizations", "list_transactions_missing_receipts", "list_transactions",
        "get_transaction", "list_receipts", "prepare_receipt_upload", "add_receipt_to_transaction", "add_receipt_to_receipt_bin"
      )
    end

    it "calls tools as the token's user" do
      result = mcp_call_tool("whoami", token: token.token)

      expect(result["isError"]).to be(false)
      expect(result["structuredContent"]).to include("id" => user.public_id, "email" => user.email)
      expect(result["structuredContent"]["scopes"]).to include("receipts:create")
      expect(result["structuredContent"]["scopes"]).not_to include("receipts:write")
    end
  end

  describe "2025-11-25 handshake lifecycle" do
    it "initializes and calls tools without a session" do
      message = mcp_request(
        "initialize",
        { protocolVersion: McpSupport::LEGACY_VERSION, capabilities: {}, clientInfo: { name: "rspec", version: "1.0.0" } },
        token: token.token,
        version: McpSupport::LEGACY_VERSION,
      )
      expect(message.dig("result", "serverInfo", "name")).to eq("hcb")

      message = mcp_request("tools/call", { name: "whoami", arguments: {} }, token: token.token, version: McpSupport::LEGACY_VERSION, id: 2)
      expect(message.dig("result", "structuredContent", "id")).to eq(user.public_id)
    end
  end

  it "sends people who open /mcp in a browser to the setup instructions" do
    get "/mcp", headers: { "Accept" => "text/html" }

    expect(response).to redirect_to("/my/settings/integrations#mcp")
  end
end
