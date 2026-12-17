# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Blazer MCP server", type: :request do
  let(:admin) { create(:user, :make_admin) }
  let(:auditor) { create(:user, :make_auditor) }
  let(:regular_user) { create(:user) }
  let(:token) { create(:api_token, user: admin, scopes: "mcp:blazer") }

  def mcp_blazer(method, params = {}, token: self.token, path: "/mcp/blazer")
    headers = { "Content-Type" => "application/json", "Accept" => "application/json, text/event-stream" }
    headers["Authorization"] = "Bearer #{token.token}" if token
    post(path, params: { jsonrpc: "2.0", id: 1, method:, params: }.to_json, headers:)
    response.parsed_body
  end

  def call_tool(arguments = {}, **options)
    mcp_blazer("tools/call", { name: "run_blazer_query", arguments: }, **options)["result"]
  end

  describe "authentication and isolation" do
    it "challenges missing or wrong-scope tokens with Blazer metadata, and isolates tokens across APIs" do
      mcp_blazer("tools/list", token: nil)
      expect(response).to have_http_status(:unauthorized)
      expect(response.headers["WWW-Authenticate"]).to include(
        'resource_metadata="http://www.example.com/.well-known/oauth-protected-resource/mcp/blazer"',
        'scope="mcp:blazer"'
      )

      [create(:api_token, user: admin, scopes: "mcp"), create(:api_token, user: admin, scopes: "read write admin:read")].each do |other|
        mcp_blazer("tools/list", token: other)
        expect(response).to have_http_status(:unauthorized)
      end

      get "/api/v4/user", headers: { "Authorization" => "Bearer #{token.token}" }
      expect(response).to have_http_status(:unauthorized)

      mcp_blazer("tools/list", path: "/mcp")
      expect(response).to have_http_status(:unauthorized)

      # Query param cannot switch /mcp into Blazer mode
      mcp_blazer("tools/list", path: "/mcp?blazer=true")
      expect(response).to have_http_status(:unauthorized)
    end

    it "restricts access to unlocked auditors/admins and rejects tokens from other OAuth apps" do
      mcp_blazer("tools/list", token: create(:api_token, user: regular_user, scopes: "mcp:blazer"))
      expect(response).to have_http_status(:forbidden)

      other_app = Doorkeeper::Application.create!(name: "Other", redirect_uri: "https://example.com/cb", confidential: false, owner: admin, scopes: "")
      mcp_blazer("tools/list", token: create(:api_token, user: admin, scopes: "mcp:blazer", application: other_app))
      expect(response).to have_http_status(:forbidden)

      [token,
       create(:api_token, user: auditor, scopes: "mcp:blazer"),
       create(:api_token, user: create(:user, :make_admin, pretend_is_not_admin: true), scopes: "mcp:blazer")].each do |tok|
        names = mcp_blazer("tools/list", token: tok).dig("result", "tools").map { |t| t["name"] }
        expect(response).to have_http_status(:ok)
        expect(names).to eq(["run_blazer_query"])
      end

      admin.lock!
      mcp_blazer("tools/list")
      expect(response).to have_http_status(:unauthorized)
    end
  end

  describe "run_blazer_query" do
    it "runs SQL through Blazer's sandbox, audits it, and caps rows" do
      expect do
        @result = call_tool({ sql: "SELECT 42 AS answer, 'hello' AS greeting" })
      end.to change(Blazer::Audit, :count).by(1)

      expect(@result["isError"]).to be_falsey
      expect(@result["structuredContent"]).to eq(
        "data_source" => "main", "columns" => ["answer", "greeting"], "rows" => [[42, "hello"]],
        "row_count" => 1, "total_rows" => 1, "truncated" => false
      )
      expect(Blazer::Audit.last).to have_attributes(user: admin, data_source: "main", statement: "SELECT 42 AS answer, 'hello' AS greeting")

      capped = call_tool({ sql: "SELECT generate_series(1, 5) AS n", limit: 2 })["structuredContent"]
      expect(capped).to include("rows" => [[1], [2]], "row_count" => 2, "total_rows" => 5, "truncated" => true)
    end

    it "returns SQL, validation, and sandbox errors as MCP tool errors" do
      expect { @err = call_tool({ sql: "SELECT * FROM table_that_does_not_exist_xyz" }) }.to change(Blazer::Audit, :count).by(1)
      expect(@err["isError"]).to be(true)
      expect(@err.dig("content", 0, "text")).to include("table_that_does_not_exist_xyz")

      expect(call_tool({ sql: "   " })["isError"]).to be(true)
      expect(call_tool({ sql: "SELECT 1", data_source: "nope" }).dig("content", 0, "text")).to include("Unknown data_source", "main")

      allow(Rails.env).to receive(:production?).and_return(true)
      allow(ENV).to receive(:[]).and_call_original
      allow(ENV).to receive(:[]).with("BLAZER_DATABASE_URL").and_return(nil)
      expect(call_tool({ sql: "SELECT 1" }).dig("content", 0, "text")).to include("BLAZER_DATABASE_URL")
    end

    it "enforces rate limits, concurrency slots, binary serialization, and direct-call auth" do
      binary_result = Blazer::Result.new(Blazer.data_sources["main"], ["raw"], [["\xDE\xAD\xBE\xEF".b]], nil, nil, false)
      allow_any_instance_of(Blazer::RunStatement).to receive(:perform).and_return(binary_result)
      expect(call_tool({ sql: "SELECT 1" }).dig("structuredContent", "rows")).to eq([["<binary 4 bytes>"]])

      taken = McpService::Tools::RunBlazerQuery::SLOTS.drain_permits
      begin
        expect(call_tool({ sql: "SELECT 1" }).dig("content", 0, "text")).to include("busy")
      ensure
        McpService::Tools::RunBlazerQuery::SLOTS.release(taken)
      end

      allow(Rails).to receive(:cache).and_return(ActiveSupport::Cache::MemoryStore.new)
      stub_const("McpService::Tools::RunBlazerQuery::QUERIES_PER_MINUTE", 1)
      expect(call_tool({ sql: "SELECT 1" })["isError"]).to be_falsey
      expect(call_tool({ sql: "SELECT 1" }).dig("content", 0, "text")).to include("too quickly")

      ctx = McpService::Context.new(user: regular_user, token: create(:api_token, user: regular_user, scopes: "mcp:blazer"))
      direct = McpService::Tools::RunBlazerQuery.call(server_context: { hcb: ctx }, sql: "SELECT 1")
      expect(direct.error?).to be(true)
      expect(direct.content.first[:text]).to include("permission")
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

    def sign_in(user)
      session = create(:user_session, user:, expiration_at: 1.hour.from_now)
      allow_any_instance_of(SessionsHelper).to receive(:find_current_session).and_return(session)
    end

    def register
      post "/mcp/blazer/oauth/register", params: { client_name: "Claude Code", redirect_uris: [redirect_uri] }.to_json, headers: { "Content-Type" => "application/json" }
      response.parsed_body
    end

    def exchange(code, **extra)
      post "/api/v4/oauth/token", params: { grant_type: "authorization_code", code:, client_id: "hcb-blazer-mcp", redirect_uri:, **extra }
      response.parsed_body
    end

    it "advertises discovery metadata, registers hcb-blazer-mcp, and signs admins in with PKCE" do
      get "/.well-known/oauth-protected-resource/mcp/blazer"
      expect(response.parsed_body).to include("resource" => "http://www.example.com/mcp/blazer", "authorization_servers" => ["http://www.example.com/mcp/blazer"], "scopes_supported" => ["mcp:blazer"])

      get "/.well-known/oauth-authorization-server/mcp/blazer"
      expect(response.parsed_body).to include("issuer" => "http://www.example.com/mcp/blazer", "registration_endpoint" => "http://www.example.com/mcp/blazer/oauth/register", "scopes_supported" => ["mcp:blazer"])

      expect(register).to include("client_id" => "hcb-blazer-mcp", "scope" => "mcp:blazer")
      sign_in(admin)

      get "/api/v4/oauth/authorize", params: authorize_params
      expect(response.body).to include("Connect an AI app to HCB Blazer?", "read-only SQL queries", "Blazer's audit log")

      post "/api/v4/oauth/authorize", params: authorize_params.except(:code_challenge, :code_challenge_method)
      no_pkce_code = Rack::Utils.parse_query(URI.parse(response.location).query).fetch("code")
      expect(exchange(no_pkce_code)["error"]).to eq("invalid_grant")

      post "/api/v4/oauth/authorize", params: authorize_params
      code = Rack::Utils.parse_query(URI.parse(response.location).query).fetch("code")
      issued = exchange(code, code_verifier:)
      expect(issued).to include("access_token", "refresh_token", "scope" => "mcp:blazer")

      admin.update!(access_level: :user)
      post "/api/v4/oauth/token", params: { grant_type: "refresh_token", refresh_token: issued["refresh_token"], client_id: "hcb-blazer-mcp" }
      expect(response.parsed_body["error"]).to eq("invalid_grant")
    end

    it "blocks non-auditors and other OAuth applications from requesting mcp:blazer" do
      register
      sign_in(regular_user)
      post "/api/v4/oauth/authorize", params: authorize_params
      expect(Doorkeeper::AccessGrant.count).to eq(0)

      other_app = Doorkeeper::Application.create!(name: "Other", redirect_uri:, confidential: false, owner: admin, scopes: "")
      sign_in(admin)
      post "/api/v4/oauth/authorize", params: authorize_params.merge(client_id: other_app.uid)
      expect(Doorkeeper::AccessGrant.count).to eq(0)
    end
  end
end
