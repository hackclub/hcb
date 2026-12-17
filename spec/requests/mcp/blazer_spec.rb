# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Blazer MCP server", type: :request do
  let(:admin) { create(:user, :make_admin) }
  let(:auditor) { create(:user, :make_auditor) }
  let(:regular_user) { create(:user) }
  let(:token) { create(:api_token, user: admin, scopes: "mcp:blazer") }

  def mcp_blazer(method, params = {}, token: self.token)
    headers = { "Content-Type" => "application/json", "Accept" => "application/json, text/event-stream" }
    headers["Authorization"] = "Bearer #{token.token}" if token
    post("/mcp/blazer", params: { jsonrpc: "2.0", id: 1, method:, params: }.to_json, headers:)
    response.parsed_body
  end

  def call_tool(name, arguments = {}, **options)
    mcp_blazer("tools/call", { name:, arguments: }, **options)["result"]
  end

  describe "authentication and isolation" do
    it "requires a token, and points to Blazer MCP's metadata and scope" do
      mcp_blazer("tools/list", token: nil)

      expect(response).to have_http_status(:unauthorized)
      expect(response.headers["WWW-Authenticate"]).to include(
        'resource_metadata="http://www.example.com/.well-known/oauth-protected-resource/mcp/blazer"',
        'scope="mcp:blazer"'
      )
    end

    it "refuses regular mcp tokens" do
      mcp_blazer("tools/list", token: create(:api_token, user: admin, scopes: "mcp"))

      expect(response).to have_http_status(:unauthorized)
    end

    it "refuses v4 API tokens" do
      mcp_blazer("tools/list", token: create(:api_token, user: admin, scopes: "read write admin:read"))

      expect(response).to have_http_status(:unauthorized)
    end

    it "refuses locked users" do
      admin.lock!

      mcp_blazer("tools/list")

      expect(response).to have_http_status(:unauthorized)
    end

    it "refuses non-auditor users even with a mcp:blazer token" do
      mcp_blazer("tools/list", token: create(:api_token, user: regular_user, scopes: "mcp:blazer"))

      expect(response).to have_http_status(:forbidden)
    end

    it "allows auditors, admins, and admins pretending not to be admins" do
      auditor_token = create(:api_token, user: auditor, scopes: "mcp:blazer")
      pretending_admin = create(:user, :make_admin, pretend_is_not_admin: true)
      pretending_token = create(:api_token, user: pretending_admin, scopes: "mcp:blazer")

      [token, auditor_token, pretending_token].each do |tok|
        names = mcp_blazer("tools/list", token: tok).dig("result", "tools").map { |t| t["name"] }
        expect(response).to have_http_status(:ok)
        expect(names).to contain_exactly("run_blazer_query")
      end
    end

    it "isn't usable on the v4 API or regular /mcp" do
      get "/api/v4/user", headers: { "Authorization" => "Bearer #{token.token}" }
      expect(response).to have_http_status(:unauthorized)

      post "/mcp",
           params: { jsonrpc: "2.0", id: 1, method: "tools/list", params: {} }.to_json,
           headers: { "Content-Type" => "application/json", "Accept" => "application/json, text/event-stream", "Authorization" => "Bearer #{token.token}" }
      expect(response).to have_http_status(:unauthorized)
    end

    it "initializes as hcb-blazer" do
      body = mcp_blazer("initialize", { protocolVersion: "2025-06-18", capabilities: {}, clientInfo: { name: "rspec", version: "1.0" } })

      expect(response).to have_http_status(:ok)
      expect(body.dig("result", "serverInfo", "name")).to eq("hcb-blazer")
    end
  end

  describe "run_blazer_query" do
    it "runs a query through Blazer's sandbox and writes a Blazer::Audit" do
      event = create(:event, name: "Blazer MCP Event")

      expect do
        @result = call_tool("run_blazer_query", { sql: "SELECT id, name FROM events WHERE id = #{event.id}" })
      end.to change(Blazer::Audit, :count).by(1)

      expect(@result["isError"]).to be_falsey
      expect(@result["structuredContent"]).to eq(
        "data_source" => "main",
        "columns"     => ["id", "name"],
        "rows"        => [[event.id, "Blazer MCP Event"]],
        "row_count"   => 1,
        "total_rows"  => 1,
        "truncated"   => false
      )
      expect(Blazer::Audit.last).to have_attributes(
        user: admin,
        data_source: "main",
        statement: "SELECT id, name FROM events WHERE id = #{event.id}"
      )
    end

    it "caps returned rows at limit and flags truncation" do
      result = call_tool("run_blazer_query", { sql: "SELECT generate_series(1, 5) AS n", limit: 2 })

      expect(result["isError"]).to be_falsey
      expect(result["structuredContent"]).to eq(
        "data_source" => "main",
        "columns"     => ["n"],
        "rows"        => [[1], [2]],
        "row_count"   => 2,
        "total_rows"  => 5,
        "truncated"   => true
      )
    end

    it "returns SQL errors as MCP tool errors and audits them" do
      expect do
        @result = call_tool("run_blazer_query", { sql: "SELECT * FROM table_that_does_not_exist_xyz" })
      end.to change(Blazer::Audit, :count).by(1)

      expect(@result["isError"]).to be(true)
      expect(@result.dig("content", 0, "text")).to include("table_that_does_not_exist_xyz")
      expect(Blazer::Audit.last).to have_attributes(
        user: admin,
        statement: "SELECT * FROM table_that_does_not_exist_xyz"
      )
    end

    it "rejects blank SQL" do
      result = call_tool("run_blazer_query", { sql: "   " })

      expect(result["isError"]).to be(true)
      expect(result.dig("content", 0, "text")).to include("SQL query")
    end

    it "rejects unknown data sources" do
      result = call_tool("run_blazer_query", { sql: "SELECT 1", data_source: "nope" })

      expect(result["isError"]).to be(true)
      expect(result.dig("content", 0, "text")).to include("Unknown data_source", "main")
    end

    it "fails closed in production when BLAZER_DATABASE_URL is unset" do
      allow(Rails.env).to receive(:production?).and_return(true)
      allow(ENV).to receive(:[]).and_call_original
      allow(ENV).to receive(:[]).with("BLAZER_DATABASE_URL").and_return(nil)

      result = call_tool("run_blazer_query", { sql: "SELECT 1" })

      expect(result["isError"]).to be(true)
      expect(result.dig("content", 0, "text")).to include("BLAZER_DATABASE_URL")
    end

    it "limits how many queries a user can run in a minute" do
      allow(Rails).to receive(:cache).and_return(ActiveSupport::Cache::MemoryStore.new)
      stub_const("McpService::Tools::RunBlazerQuery::QUERIES_PER_MINUTE", 1)

      first = call_tool("run_blazer_query", { sql: "SELECT 1 AS ok" })
      second = call_tool("run_blazer_query", { sql: "SELECT 1 AS ok" })

      expect(first["isError"]).to be_falsey
      expect(second["isError"]).to be(true)
      expect(second.dig("content", 0, "text")).to include("too quickly")
    end

    it "turns a query away while the web server's query slots are taken" do
      taken = McpService::Tools::RunBlazerQuery::SLOTS.drain_permits

      result = call_tool("run_blazer_query", { sql: "SELECT 1" })

      expect(result["isError"]).to be(true)
      expect(result.dig("content", 0, "text")).to include("busy")
    ensure
      McpService::Tools::RunBlazerQuery::SLOTS.release(taken)
    end

    it "handles binary values without breaking JSON serialization" do
      binary_result = Blazer::Result.new(Blazer.data_sources["main"], ["raw"], [["\xDE\xAD\xBE\xEF".b]], nil, nil, false)
      allow_any_instance_of(Blazer::RunStatement).to receive(:perform).and_return(binary_result)

      result = call_tool("run_blazer_query", { sql: "SELECT E'\\\\xDEADBEEF'::bytea AS raw" })

      expect(result["isError"]).to be_falsey
      expect(result.dig("structuredContent", "columns")).to eq(["raw"])
      expect(result.dig("structuredContent", "rows")).to eq([["<binary 4 bytes>"]])
    end

    it "enforces auditor access even when the tool is called directly" do
      context = McpService::Context.new(user: regular_user, token: create(:api_token, user: regular_user, scopes: "mcp:blazer"))
      response = McpService::Tools::RunBlazerQuery.call(server_context: { hcb: context }, sql: "SELECT 1")

      expect(response.error?).to be(true)
      expect(response.content.first[:text]).to include("permission")
    end
  end

  describe "OAuth sign-in" do
    let(:code_verifier) { SecureRandom.urlsafe_base64(48) }
    let(:code_challenge) { Base64.urlsafe_encode64(Digest::SHA256.digest(code_verifier), padding: false) }
    let(:redirect_uri) { "http://localhost:61234/callback" }
    let(:authorize_params) do
      { client_id: "hcb-blazer-mcp", redirect_uri:, response_type: "code", scope: "mcp:blazer", state: "xyz", code_challenge:, code_challenge_method: "S256" }
    end

    before { allow(User).to receive(:system_user).and_return(create(:user, email: User::SYSTEM_USER_EMAIL)) }

    def register(redirect_uris)
      post "/mcp/blazer/oauth/register", params: { client_name: "Claude Code", redirect_uris: }.to_json, headers: { "Content-Type" => "application/json" }
      response.parsed_body
    end

    def sign_in(user)
      session = create(:user_session, user:, expiration_at: 1.hour.from_now)
      allow_any_instance_of(SessionsHelper).to receive(:find_current_session).and_return(session)
    end

    def authorization_code(params = authorize_params)
      post "/api/v4/oauth/authorize", params: params
      expect(response).to have_http_status(:redirect)
      Rack::Utils.parse_query(URI.parse(response.location).query).fetch("code")
    end

    def exchange(code, **extra)
      post "/api/v4/oauth/token", params: { grant_type: "authorization_code", code:, client_id: "hcb-blazer-mcp", redirect_uri:, **extra }
      response.parsed_body
    end

    it "advertises Blazer MCP discovery metadata" do
      get "/.well-known/oauth-protected-resource/mcp/blazer"
      expect(response.parsed_body).to include(
        "resource"              => "http://www.example.com/mcp/blazer",
        "authorization_servers" => ["http://www.example.com/mcp/blazer"],
        "scopes_supported"      => ["mcp:blazer"],
        "resource_name"         => "HCB Blazer"
      )

      get "/.well-known/oauth-authorization-server/mcp/blazer"
      expect(response.parsed_body).to include(
        "issuer"                 => "http://www.example.com/mcp/blazer",
        "authorization_endpoint" => "http://www.example.com/api/v4/oauth/authorize",
        "token_endpoint"         => "http://www.example.com/api/v4/oauth/token",
        "registration_endpoint"  => "http://www.example.com/mcp/blazer/oauth/register",
        "scopes_supported"       => ["mcp:blazer"]
      )
    end

    it "registers clients against the shared hcb-blazer-mcp application" do
      body = register(["http://localhost:54321/callback"])

      expect(response).to have_http_status(:created)
      expect(body).to include("client_id" => "hcb-blazer-mcp", "scope" => "mcp:blazer")
      expect(Doorkeeper::Application.find_by!(uid: "hcb-blazer-mcp")).to have_attributes(
        confidential: false,
        scopes: Doorkeeper::OAuth::Scopes.from_string("mcp:blazer")
      )
    end

    it "shows a Blazer-specific consent screen and issues a token for admins" do
      register(["http://localhost:54321/callback"])
      sign_in(admin)

      get "/api/v4/oauth/authorize", params: authorize_params
      expect(response).to have_http_status(:ok)
      expect(response.body).to include("Connect an AI app to HCB Blazer?", "read-only SQL queries", "Blazer's audit log")

      issued = exchange(authorization_code, code_verifier:)
      expect(issued).to include("access_token", "refresh_token", "scope" => "mcp:blazer")

      post "/mcp/blazer",
           params: { jsonrpc: "2.0", id: 1, method: "tools/list" }.to_json,
           headers: { "Content-Type" => "application/json", "Accept" => "application/json, text/event-stream", "Authorization" => "Bearer #{issued["access_token"]}" }
      expect(response).to have_http_status(:ok)
      expect(response.parsed_body.dig("result", "tools").map { |t| t["name"] }).to eq(["run_blazer_query"])
    end

    it "blocks non-auditors from authorizing hcb-blazer-mcp" do
      register(["http://localhost:54321/callback"])
      sign_in(regular_user)

      post "/api/v4/oauth/authorize", params: authorize_params

      expect(Doorkeeper::AccessGrant.count).to eq(0)
    end

    it "requires PKCE for mcp:blazer grants" do
      register(["http://localhost:54321/callback"])
      sign_in(admin)

      code = authorization_code(authorize_params.except(:code_challenge, :code_challenge_method))

      expect(exchange(code)["error"]).to eq("invalid_grant")
      expect(ApiToken.count).to eq(0)
    end

    it "blocks refreshing a mcp:blazer token if auditor access was revoked" do
      register(["http://localhost:54321/callback"])
      sign_in(admin)

      issued = exchange(authorization_code, code_verifier:)
      admin.update!(access_level: :user)

      post "/api/v4/oauth/token", params: { grant_type: "refresh_token", refresh_token: issued["refresh_token"], client_id: "hcb-blazer-mcp" }

      expect(response).to have_http_status(:bad_request)
      expect(response.parsed_body["error"]).to eq("invalid_grant")
    end
  end
end
