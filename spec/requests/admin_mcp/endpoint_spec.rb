# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Admin MCP endpoint", type: :request do
  let(:user) { create(:user, access_level: :admin) }
  let(:credentials) { AdminMcp::Connection.generate_for(user:, name: "Test agent") }
  let(:connection) { credentials.first }
  let(:raw_token) { credentials.last }

  def mcp(method, params = {}, token: raw_token)
    headers = { "Content-Type" => "application/json", "Accept" => "application/json, text/event-stream" }
    headers["Authorization"] = "Bearer #{token}" if token
    post("/admin/mcp", params: { jsonrpc: "2.0", id: 1, method:, params: }.to_json, headers:)
    response.parsed_body
  end

  def whoami(arguments = {})
    mcp("tools/call", { name: "whoami", arguments: }).fetch("result")
  end

  it "rejects unauthenticated, locked, and revoked connections without logging tool calls" do
    mcp("tools/list", token: nil)
    expect(response).to have_http_status(:unauthorized)
    expect(response.headers["WWW-Authenticate"]).to eq(%(Bearer resource_metadata="#{admin_mcp_protected_resource_metadata_url}", scope="admin_mcp"))

    user.update!(locked_at: Time.current)
    mcp("tools/list")
    expect(response).to have_http_status(:unauthorized)

    user.update!(locked_at: nil)
    connection.disconnect!
    mcp("tools/list")
    expect(response).to have_http_status(:unauthorized)
    expect(connection.reload.last_used_at).to be_nil
    expect(connection.tool_call_logs).to be_empty
  end

  it "initializes, lists tools, and logs a whoami call" do
    body = mcp("initialize", { protocolVersion: "2025-06-18", capabilities: {}, clientInfo: { name: "rspec", version: "1.0" } })
    expect(response).to have_http_status(:ok)
    expect(body.dig("result", "serverInfo", "name")).to eq("hcb-admin")

    body = mcp("tools/list")
    expect(response).to have_http_status(:ok)
    expect(body.dig("result", "tools").pluck("name")).to eq(AdminMcp::Server::TOOLS.map(&:name_value))

    arguments = { "intent" => "Check access", "sequence_id" => "example-sequence" }
    result = whoami(arguments)
    expect(response).to have_http_status(:ok)
    expect(result["isError"]).to be false
    expect(JSON.parse(result.fetch("content").sole.fetch("text"))).to eq("user_id" => user.public_id, "staff_read" => true, "staff_write" => true)
    expect(connection.reload.last_used_at).to be_present
    expect(connection.tool_call_logs.sole).to have_attributes(
      user:, tool_name: "whoami", arguments_redacted: arguments, intent: arguments["intent"], sequence_id: arguments["sequence_id"],
      status: "ok", error_code: nil, duration_ms: be >= 0
    )
  end

  it "honors pretend mode set by either the user or the connection" do
    user.update!(pretend_is_not_admin: true)
    expect(whoami["structuredContent"]).to include("staff_read" => false, "staff_write" => false)
    expect(user.reload).to be_pretend_is_not_admin

    user.update!(pretend_is_not_admin: false)
    connection.update!(pretend_is_not_admin: true)
    expect(whoami["structuredContent"]).to include("staff_read" => false, "staff_write" => false)
    expect(user.reload).not_to be_pretend_is_not_admin
    expect(connection.tool_call_logs.first).to have_attributes(arguments_redacted: {}, intent: "Check agent identity and permissions", sequence_id: nil)
  end

  it "allows connection preferences to tighten but never loosen HCB action classifications" do
    connection.update!(action_permissions: { add_internal_comment: "require_approval", add_tag: "block", create_disbursement: "allow" })
    context = AdminMcp::Context.new(connection:)

    expect(context.effective_action_policy(:add_internal_comment, :internal_reversible)).to eq("require_approval")
    expect(context.effective_action_policy(:add_tag, :internal_reversible)).to eq("block")
    expect(context.effective_action_policy(:create_disbursement, :requires_approval)).to eq("require_approval")
    expect(context.effective_action_policy(:impersonate_user, :prohibited)).to eq("block")
    expect(context.effective_action_policy(:unset, :internal_reversible)).to eq("allow")
    expect { context.effective_action_policy(:unset, :unknown) }.to raise_error(KeyError)
  end
end
