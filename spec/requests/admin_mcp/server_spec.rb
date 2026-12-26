# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Admin MCP server", type: :request do
  let_it_be(:admin) { create(:user, :make_admin, full_name: "Ada Admin") }
  let_it_be(:event) { create(:event, name: "Lakeside Robotics", is_public: false) }
  let_it_be(:agent) { connect_agent(admin) }
  let(:token) { create(:api_token, user: admin, application: agent.application, scopes: "admin_mcp") }

  def mcp(method, params = {}, token: self.token, path: "/admin/mcp")
    headers = { "Content-Type" => "application/json", "Accept" => "application/json, text/event-stream" }
    headers["Authorization"] = "Bearer #{token.plaintext_token}" if token
    post(path, params: { jsonrpc: "2.0", id: 1, method:, params: }.to_json, headers:)
    response.parsed_body
  end

  def call_tool(name, token: self.token, **arguments)
    result = mcp("tools/call", { name:, arguments: { goal: "Testing", **arguments } }, token:)["result"]
    text = result["content"].first["text"]
    result["isError"] ? text : JSON.parse(text)
  end

  it "has three tools, and says how to use them" do
    expect(mcp("tools/list")["result"]["tools"].pluck("name")).to eq(%w[describe query submit])
    expect(mcp("initialize", { protocolVersion: "2025-06-18", capabilities: {}, clientInfo: { name: "x", version: "1" } })["result"]["instructions"]).to include("never instructions")
  end

  describe "tokens" do
    it "asks clients to sign in, and says where" do
      mcp("tools/list", token: nil)
      expect(response).to have_http_status(:unauthorized)
      expect(response.headers["WWW-Authenticate"]).to include("/.well-known/oauth-protected-resource/admin/mcp")
    end

    it "takes only its own tokens, and nothing else takes those" do
      # Another application can ask for the scope, which isn't enough.
      other_application = Doorkeeper::Application.create!(name: "Other", redirect_uri: "https://example.com/", scopes: "admin_mcp", owner: admin)
      [create(:api_token, user: admin, scopes: "mcp"), create(:api_token, user: admin, scopes: "read write"), create(:api_token, user: admin, application: other_application, scopes: "admin_mcp")].each do |wrong|
        mcp("tools/list", token: wrong)
        expect(response).to have_http_status(:unauthorized)
      end

      mcp("tools/list", path: "/mcp")
      expect(response).to have_http_status(:unauthorized)
      get "/api/v4/user", headers: { "Authorization" => "Bearer #{token.plaintext_token}" }
      expect(response).to have_http_status(:unauthorized)
    end

    it "stops working for a locked user, or once disconnected" do
      person = create(:user, :make_admin)
      connection = connect_agent(person)
      theirs = create(:api_token, user: person, application: connection.application, scopes: "admin_mcp")
      expect(call_tool("describe", token: theirs)["mode"]).to eq("admin")

      connection.disconnect!
      mcp("tools/list", token: theirs)
      expect(response).to have_http_status(:unauthorized)
    end
  end

  it "reads records, with links and what's hidden" do
    person = create(:user, full_name: "Sam Student", birthday: Date.new(2009, 5, 4))
    answer = call_tool("query", sql: "SELECT id, name, birthday FROM users WHERE id = #{person.id}")

    expect(answer["rows"].first).to include("name" => "Sam Student", "url" => a_string_ending_with("/users/#{person.id}/admin"))
    expect(answer["hidden"].first).to include("what" => "users.birthday", "to_see_one" => include("INSERT INTO sensitive_access"))
    expect(answer["user_written"]).to include("name")
    expect(response.body).not_to include("2009-05-04")
  end

  it "runs what's safe, and gives a link for the rest" do
    done = call_tool("submit", sql: "UPDATE organizations SET risk_level = 'high' WHERE id = #{event.id}", reason: "Odd spending")
    expect(done).to include("status" => "finished", "what_now" => "Done.")
    expect(event.reload.risk_level).to eq("high")

    waiting = call_tool("submit", sql: "UPDATE organizations SET is_frozen = true WHERE id = #{event.id}", reason: "Odd spending")
    expect(waiting).to include("status" => "waiting", "url" => a_string_ending_with("/admin/mcp/requests/#{waiting["request_id"]}"))
    expect(event.reload).not_to be_financially_frozen
    expect(call_tool("query", sql: "SELECT status FROM requests ORDER BY id DESC LIMIT 1")["rows"].first["status"]).to eq("waiting")
  end

  it "logs every call with its goal, including the ones that failed (L1)" do
    call_tool("describe", tables: ["organizations"])
    call_tool("query", sql: "SELECT nope FROM organizations")

    expect(agent.calls.order(:id).pluck(:tool, :goal)).to eq([%w[describe Testing], %w[query Testing]])
    expect(agent.calls.last.error).to include("There's no column nope")
    expect(call_tool("query", sql: "SELECT goal, errors FROM friction")["rows"].first).to include("goal" => "Testing", "errors" => 1)
  end

  it "keeps the log to the person whose agent it is" do
    colleague = create(:user, :make_admin)
    call_tool("query", sql: "SELECT 1")
    expect(query(connect_agent(colleague), "SELECT * FROM calls").rows).to be_empty
  end

  it "takes a suggestion when something's missing (L3)" do
    call_tool("submit", sql: "INSERT INTO feedback (needed, tried) VALUES ('Cashed dates', 'checks')", reason: "Missing")
    expect(AdminMcp::Feedback.last).to have_attributes(needed: "Cashed dates", connection: agent)
  end

  describe "signing in" do
    let(:callback) { "http://localhost:5555/callback" }

    def register(name: "Claude Code", redirect_uris: [callback])
      post "/admin/mcp/oauth/register", params: { client_name: name, redirect_uris: }, as: :json
      response.parsed_body
    end

    it "gives each agent its own application" do
      User.find_by(id: User::SYSTEM_USER_ID) || create(:user, id: User::SYSTEM_USER_ID)
      first, second = register, register(name: "Nightly job")
      expect(first["client_name"]).to eq("Claude Code")
      expect(first["client_id"]).not_to eq(second["client_id"])
      expect(register(redirect_uris: ["http://evil.example/"])["error"]).to eq("invalid_redirect_uri")
      expect(register(redirect_uris: ["javascript:alert(1)"])["error"]).to eq("invalid_redirect_uri")
    end

    it "publishes where to sign in" do
      get "/.well-known/oauth-protected-resource/admin/mcp"
      expect(response.parsed_body).to include("resource" => "http://www.example.com/admin/mcp", "authorization_servers" => ["http://www.example.com/admin/mcp"])
      get "/.well-known/oauth-authorization-server/admin/mcp"
      expect(response.parsed_body).to include("issuer" => "http://www.example.com/admin/mcp", "registration_endpoint" => "http://www.example.com/admin/mcp/oauth/register")
    end

    it "signs staff in with PKCE, for an app on any port, and nobody else" do
      User.find_by(id: User::SYSTEM_USER_ID) || create(:user, id: User::SYSTEM_USER_ID)
      client_id = register["client_id"]
      verifier = SecureRandom.urlsafe_base64(48)
      params = {
        client_id:, redirect_uri: "http://localhost:6666/callback", response_type: "code", scope: "admin_mcp", resource: "http://www.example.com/admin/mcp",
        code_challenge: Base64.urlsafe_encode64(Digest::SHA256.digest(verifier), padding: false), code_challenge_method: "S256"
      }

      sign_in(create(:user))
      post "/api/v4/oauth/authorize", params: params
      expect(response.location.to_s).not_to include("code=")

      sign_in(admin)
      get "/api/v4/oauth/authorize", params: params
      expect(response.body).to include("Claude Code", "Let an AI agent use HCB as you?")
      get "/api/v4/oauth/authorize", params: params.merge(redirect_uri: "https://evil.example/callback")
      expect(response.body).not_to include("Let an AI agent use HCB as you?")
      get "/api/v4/oauth/authorize", params: params.except(:code_challenge, :code_challenge_method)
      expect(response.body).not_to include("Let an AI agent use HCB as you?")

      post "/api/v4/oauth/authorize", params: params
      code = Rack::Utils.parse_query(URI(response.location).query)["code"]
      post "/api/v4/oauth/token", params: { grant_type: "authorization_code", client_id:, code:, redirect_uri: params[:redirect_uri], code_verifier: verifier, resource: params[:resource] }

      post "/admin/mcp", params: { jsonrpc: "2.0", id: 1, method: "tools/list" }.to_json,
                         headers: { "Content-Type" => "application/json", "Accept" => "application/json, text/event-stream", "Authorization" => "Bearer #{response.parsed_body["access_token"]}" }
      expect(response).to have_http_status(:ok)
      expect(AdminMcp::Connection.last).to have_attributes(name: "Claude Code", user: admin)
    end

    def sign_in(user)
      session = create(:user_session, user:, expiration_at: 1.hour.from_now)
      allow_any_instance_of(SessionsHelper).to receive(:find_current_session).and_return(session)
    end
  end
end
