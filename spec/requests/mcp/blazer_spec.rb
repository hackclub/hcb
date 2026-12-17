# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Blazer MCP tool", type: :request do
  let(:admin) { create(:user, :make_admin) }
  let(:auditor) { create(:user, :make_auditor) }
  let(:regular_user) { create(:user) }
  let(:token) { create(:api_token, user: admin, scopes: "mcp mcp:blazer") }

  def mcp(method, params = {}, token: self.token)
    headers = { "Content-Type" => "application/json", "Accept" => "application/json, text/event-stream" }
    headers["Authorization"] = "Bearer #{token.token}" if token
    post("/mcp", params: { jsonrpc: "2.0", id: 1, method:, params: }.to_json, headers:)
    response.parsed_body
  end

  def call_blazer(arguments = {}, **options)
    mcp("tools/call", { name: "run_blazer_query", arguments: }, **options)["result"]
  end

  def tool_names(tok = token)
    mcp("tools/list", token: tok).dig("result", "tools").map { |t| t["name"] }
  end

  describe "access control and token isolation" do
    it "only exposes run_blazer_query to auditors/admins whose hcb-mcp token has mcp:blazer" do
      other_app = Doorkeeper::Application.create!(name: "Other", redirect_uri: "https://example.com/cb", confidential: false, owner: admin, scopes: "")

      [
        create(:api_token, user: admin, scopes: "mcp"),
        create(:api_token, user: regular_user, scopes: "mcp mcp:blazer"),
        create(:api_token, user: admin, scopes: "mcp mcp:blazer", application: other_app)
      ].each do |disallowed|
        expect(tool_names(disallowed)).not_to include("run_blazer_query")
      end

      [
        token,
        create(:api_token, user: auditor, scopes: "mcp mcp:blazer"),
        create(:api_token, user: create(:user, :make_admin, pretend_is_not_admin: true), scopes: "mcp mcp:blazer")
      ].each do |allowed|
        expect(tool_names(allowed)).to include("run_blazer_query", "list_organizations")
      end
    end

    it "keeps mcp:blazer tokens off the v4 API and requires the mcp scope on /mcp" do
      [token, create(:api_token, user: admin, scopes: "mcp:blazer")].each do |tok|
        get "/api/v4/user", headers: { "Authorization" => "Bearer #{tok.token}" }
        expect(response).to have_http_status(:unauthorized)
      end

      mcp("tools/list", token: create(:api_token, user: admin, scopes: "mcp:blazer"))
      expect(response).to have_http_status(:unauthorized)
    end
  end

  describe "run_blazer_query" do
    it "runs SQL through Blazer's sandbox, audits it, and caps rows" do
      expect do
        @result = call_blazer({ sql: "SELECT 42 AS answer, 'hello' AS greeting" })
      end.to change(Blazer::Audit, :count).by(1)

      expect(@result["isError"]).to be_falsey
      expect(@result["structuredContent"]).to eq(
        "data_source" => "main", "columns" => ["answer", "greeting"], "rows" => [[42, "hello"]],
        "row_count" => 1, "total_rows" => 1, "truncated" => false
      )
      expect(Blazer::Audit.last).to have_attributes(user: admin, data_source: "main", statement: "SELECT 42 AS answer, 'hello' AS greeting")

      capped = call_blazer({ sql: "SELECT generate_series(1, 5) AS n", limit: 2 })["structuredContent"]
      expect(capped).to include("rows" => [[1], [2]], "row_count" => 2, "total_rows" => 5, "truncated" => true)
    end

    it "returns SQL, validation, and production config errors as MCP tool errors" do
      expect { @err = call_blazer({ sql: "SELECT * FROM table_that_does_not_exist_xyz" }) }.to change(Blazer::Audit, :count).by(1)
      expect(@err["isError"]).to be(true)
      expect(@err.dig("content", 0, "text")).to include("table_that_does_not_exist_xyz")

      expect(call_blazer({ sql: "   " })["isError"]).to be(true)
      expect(call_blazer({ sql: "SELECT 1", data_source: "nope" }).dig("content", 0, "text")).to include("Unknown data_source", "main")

      allow(Rails.env).to receive(:production?).and_return(true)
      allow(ENV).to receive(:[]).and_call_original
      allow(ENV).to receive(:[]).with("BLAZER_DATABASE_URL").and_return(nil)
      expect(call_blazer({ sql: "SELECT 1" }).dig("content", 0, "text")).to include("BLAZER_DATABASE_URL")
    end

    it "enforces rate limits, concurrency slots, binary serialization, and direct-call auth" do
      binary_result = Blazer::Result.new(Blazer.data_sources["main"], ["raw"], [["\xDE\xAD\xBE\xEF".b]], nil, nil, false)
      allow_any_instance_of(Blazer::RunStatement).to receive(:perform).and_return(binary_result)
      expect(call_blazer({ sql: "SELECT 1" }).dig("structuredContent", "rows")).to eq([["<binary 4 bytes>"]])

      taken = McpService::Tools::RunBlazerQuery::SLOTS.drain_permits
      begin
        expect(call_blazer({ sql: "SELECT 1" }).dig("content", 0, "text")).to include("busy")
      ensure
        McpService::Tools::RunBlazerQuery::SLOTS.release(taken)
      end

      allow(Rails).to receive(:cache).and_return(ActiveSupport::Cache::MemoryStore.new)
      stub_const("McpService::Tools::RunBlazerQuery::QUERIES_PER_MINUTE", 1)
      expect(call_blazer({ sql: "SELECT 1" })["isError"]).to be_falsey
      expect(call_blazer({ sql: "SELECT 1" }).dig("content", 0, "text")).to include("too quickly")

      [
        [regular_user, create(:api_token, user: regular_user, scopes: "mcp mcp:blazer")],
        [admin, create(:api_token, user: admin, scopes: "mcp")]
      ].each do |u, tok|
        direct = McpService::Tools::RunBlazerQuery.call(server_context: { hcb: McpService::Context.new(user: u, token: tok) }, sql: "SELECT 1")
        expect(direct.error?).to be(true)
        expect(direct.content.first[:text]).to include("permission")
      end
    end
  end

  describe "opt-in OAuth consent" do
    let(:code_verifier) { SecureRandom.urlsafe_base64(48) }
    let(:code_challenge) { Base64.urlsafe_encode64(Digest::SHA256.digest(code_verifier), padding: false) }
    let(:redirect_uri) { "http://localhost:61234/callback" }
    let(:authorize_params) do
      { client_id: "hcb-mcp", redirect_uri:, response_type: "code", scope: "mcp", state: "xyz", code_challenge:, code_challenge_method: "S256" }
    end

    before do
      allow(User).to receive(:system_user).and_return(create(:user, email: User::SYSTEM_USER_EMAIL))
      McpService::OauthApplication.find_or_create!
    end

    def sign_in(user)
      session = create(:user_session, user:, expiration_at: 1.hour.from_now)
      allow_any_instance_of(SessionsHelper).to receive(:find_current_session).and_return(session)
    end

    def exchange_authorized(params)
      post "/api/v4/oauth/authorize", params: params
      code = Rack::Utils.parse_query(URI.parse(response.location).query).fetch("code")
      post "/api/v4/oauth/token", params: { grant_type: "authorization_code", code:, client_id: "hcb-mcp", redirect_uri:, code_verifier: }
      response.parsed_body
    end

    it "shows an unchecked opt-in checkbox only to auditors/admins and grants mcp:blazer only when checked" do
      sign_in(regular_user)
      get "/api/v4/oauth/authorize", params: authorize_params
      expect(response.body).not_to include("include_blazer")
      expect(exchange_authorized(authorize_params.merge(include_blazer: "1"))["scope"]).to eq("mcp")

      sign_in(admin)
      get "/api/v4/oauth/authorize", params: authorize_params
      expect(response.body).to include("include_blazer", "Blazer")

      # Unchecked connect (even with a crafted scope param) never grants mcp:blazer
      expect(exchange_authorized(authorize_params.merge(scope: "mcp mcp:blazer"))["scope"]).to eq("mcp")

      # Checked connect grants mcp mcp:blazer and exposes run_blazer_query on /mcp
      issued = exchange_authorized(authorize_params.merge(include_blazer: "1"))
      expect(issued["scope"]).to eq("mcp mcp:blazer")
      expect(tool_names(ApiToken.find_by(token: issued["access_token"]))).to include("run_blazer_query")

      # Revoking auditor access immediately hides the tool and blocks refresh
      admin.update!(access_level: :user)
      expect(tool_names(ApiToken.find_by(token: issued["access_token"]))).not_to include("run_blazer_query")
      post "/api/v4/oauth/token", params: { grant_type: "refresh_token", refresh_token: issued["refresh_token"], client_id: "hcb-mcp" }
      expect(response.parsed_body["error"]).to eq("invalid_grant")
    end

    it "blocks other OAuth apps from requesting mcp:blazer" do
      other_app = Doorkeeper::Application.create!(name: "Other", redirect_uri:, confidential: false, owner: admin, scopes: "")
      sign_in(admin)

      post "/api/v4/oauth/authorize", params: authorize_params.merge(client_id: other_app.uid, scope: "mcp:blazer")

      expect(Doorkeeper::AccessGrant.count).to eq(0)
    end
  end
end
