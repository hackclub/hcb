# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Admin MCP compatibility and learning", type: :request do
  let(:user) { create(:user, :make_admin) }
  let(:credentials) { AdminMcp::Connection.generate_for(user:, name: "Learning agent") }
  let(:connection) { credentials.first }

  def rpc(method, params = {}, id: 1)
    { jsonrpc: "2.0", method:, params: }.tap { |request| request[:id] = id if id }
  end

  def mcp(message, **headers)
    post "/admin/mcp", params: message.to_json, headers: {
      "Content-Type"  => "application/json",
      "Authorization" => "Bearer #{credentials.last}",
    }.merge(headers)
  end

  def tool(name, **arguments)
    mcp(rpc("tools/call", { name:, arguments: }))
    expect(response).to have_http_status(:ok)
    response.parsed_body.fetch("result")
  end

  def sign_in(reviewer)
    session = create(:user_session, user: reviewer, expiration_at: 1.hour.from_now)
    allow_any_instance_of(SessionsHelper).to receive(:find_current_session).and_return(session)
  end

  it "records unknown tools and counts only retries with the same operation arguments" do
    [1, 2, 2].each do |id|
      mcp(rpc("tools/call", { name: "totally_fake_tool", arguments: { id:, intent: "Test unknown tool", sequence_id: "retry" } }))
      expect(response.parsed_body.dig("error", "code")).to eq(-32602)
    end

    expect(connection.tool_call_logs.where(tool_name: "totally_fake_tool").count).to eq(3)
    expect(connection.tool_call_logs.last).to have_attributes(
      status: "error", error_code: "unknown_tool", intent: "Test unknown tool", sequence_id: "retry", duration_ms: be >= 0
    )
    usage = tool("get_usage_logs").fetch("structuredContent")
    expect(usage.fetch("friction")).to include("error_count" => 3, "retries" => 1)
    expect(usage.fetch("calls").pluck("validation_message").uniq).to eq(["The requested tool is not available"])
  end

  it "publishes protected resource metadata and challenges unauthenticated clients" do
    %w[/.well-known/oauth-protected-resource/admin/mcp /admin/mcp/.well-known/oauth-protected-resource].each do |path|
      get path
      expect(response).to have_http_status(:ok)
      expect(response.parsed_body).to include(
        "resource" => "http://www.example.com/admin/mcp", "bearer_methods_supported" => ["header"], "scopes_supported" => ["admin_mcp"],
        "authorization_servers" => ["http://www.example.com"]
      )
    end
    post "/admin/mcp"
    expect(response).to have_http_status(:unauthorized)
    expect(response.headers["WWW-Authenticate"]).to include(%(resource_metadata="#{admin_mcp_protected_resource_metadata_url}"), 'scope="admin_mcp"')
  end

  it "logs authenticated protocol failures without persisting the rejected payload" do
    mcp(rpc("tools/call"))
    mcp(rpc("tools/call", { name: { secret: "Never persist this" } }))
    mcp(rpc("unsupported/method"))
    post "/admin/mcp", params: "{", headers: { "Content-Type" => "application/json", "Authorization" => "Bearer #{credentials.last}" }
    expect(response.parsed_body.dig("error", "code")).to eq(-32700)
    expect(connection.tool_call_logs.order(:id).pluck(:error_code)).to eq(%w[invalid_argument invalid_argument method_not_found parse_error])
    expect(connection.tool_call_logs.pluck(:metadata).map { |entry| entry.fetch("validation_message") }).to include("Tool name must be a nonblank string", "Method not found", "Malformed JSON")
    expect(connection.tool_call_logs.as_json.to_json).not_to include("Never persist this")
    expect(AdminMcp::FrictionAnalyzer.analyze(connection.tool_call_logs)).to include(retries: 0, abandoned_attempts: 4)
  end

  it "logs authenticated resource and transport rejections, including invalid batch members" do
    %w[resources/read resources/subscribe].each { |method| mcp(rpc(method, { uri: "hcb://unknown" })) }
    mcp(rpc("tools/list").merge(jsonrpc: "1.0"))
    mcp(rpc("tools/list"), "Mcp-Protocol-Version" => "unknown")
    mcp(rpc("tools/list"), "Accept" => "text/plain")
    mcp(rpc("tools/list"), "Content-Type" => "text/plain")
    mcp("x" * AdminMcpController::Transport::DEFAULT_MAX_REQUEST_BYTES)
    mcp([])
    mcp(Array.new(26) { rpc("tools/list") })
    mcp({ jsonrpc: "2.0" })
    expect(response.parsed_body).to include("error" => a_hash_including("code" => -32600))
    mcp([5, rpc("tools/list")])

    calls = tool("get_usage_logs").dig("structuredContent", "calls")
    expect(calls.pluck("error_code")).to match_array(%w[
                                                       invalid_argument invalid_argument invalid_request unsupported_protocol_version not_acceptable unsupported_media_type
                                                       request_too_large invalid_request invalid_request invalid_request invalid_request
                                                     ])
    expect(calls.pluck("validation_message")).to all(be_present)
    expect(calls.pluck("duration_ms")).to all(be >= 0)
  end

  it "records resource operations and transport outcomes on the authenticated connection" do
    methods = %w[resources/list resources/templates/list resources/read resources/subscribe resources/unsubscribe]
    methods.each do |method|
      mcp(rpc(method, method.end_with?("/list") ? {} : { uri: "hcb://triage" }))
      expect(response.parsed_body).to have_key("result")
    end
    mcp([rpc("notifications/initialized", id: nil), rpc("tools/list")])
    expect(response.parsed_body.pluck("id")).to eq([1])
    headers = { "Authorization" => "Bearer #{credentials.last}" }
    get "/admin/mcp", headers: headers.merge("Accept" => "application/json")
    expect(response).to have_http_status(:method_not_allowed)
    delete "/admin/mcp", headers: headers.merge("Mcp-Session-Id" => "unknown-session")
    expect(response).to have_http_status(:ok)
    expect(connection.tool_call_logs.order(:id).pluck(:tool_name, :status)).to eq(
      methods.map { |method| [method, "ok"] } + [["json_rpc/batch", "ok"], ["json_rpc", "error"], ["session/delete", "ok"]]
    )
    expect(connection.tool_call_logs.pluck(:duration_ms)).to all(be >= 0)
  end

  it "returns and exports a safe validation message for a missing action target type" do
    result = tool("request_actions", actions: [{ action_name: "update_event_name", target_id: 1 }], reason: "Review", idempotency_key: "missing-target")
    expect(JSON.parse(result.fetch("content").sole.fetch("text"))).to include("message" => "Missing target_type for update_event_name")
    expect(tool("get_usage_logs").dig("structuredContent", "calls").sole).to include("validation_message" => "Missing target_type for update_event_name")
    sign_in(user)
    get admin_mcp_settings_path
    expect(response.body).to include("Missing target_type for update_event_name")
  end

  it "logs invalid unsubscribe requests and oversized authenticated session IDs without storing the header" do
    [{ uri: {} }, { uri: "hcb://unknown" }, {}].each do |params|
      mcp(rpc("resources/unsubscribe", params))
      expect(response.parsed_body.dig("error", "code")).to eq(-32602)
    end

    oversized = "a" * 129
    mcp(rpc("tools/list"), "Mcp-Session-Id" => oversized)
    expect(response).to have_http_status(:bad_request)
    mcp(rpc("tools/list"), "Mcp-Session-Id" => "a" * 128)
    expect(response).to have_http_status(:ok)
    mcp(rpc("tools/list"), "Mcp-Session-Id" => oversized, "Authorization" => "Bearer invalid-token")
    expect(response).to have_http_status(:unauthorized)
    expect(connection.tool_call_logs.pluck(:error_code)).to match_array(%w[invalid_argument invalid_argument invalid_argument invalid_request])
    expect(connection.tool_call_logs.last.metadata).to include("validation_message" => "Mcp-Session-Id must be at most 128 bytes")
    expect(connection.tool_call_logs.as_json.to_json).not_to include(oversized)
  end

  it "shows an escaped sequence ID on its individual Settings call entry" do
    tool("whoami", sequence_id: "workflow <tag>")
    sign_in(user)
    get admin_mcp_settings_path

    entry = Nokogiri::HTML(response.body).at_css("section[aria-labelledby='calls-title'] li")
    expect(entry.text).to include("whoami", "Sequence ID (untrusted): workflow <tag>")
    expect(entry.at_css("tag")).to be_nil
  end

  it "does not confuse distinct malformed inputs with identical redacted arguments" do
    %w[first second second].each { |secret| tool("get_record", password: secret) }
    calls = connection.tool_call_logs.order(:id).to_a
    expect(calls.map(&:arguments_redacted).uniq).to eq([{ "password" => "[REDACTED]" }])
    expect(calls.map { |call| call.metadata["arguments_fingerprint"] }.uniq.size).to eq(2)
    expect(calls.last.metadata.fetch("validation_message")).to eq("Missing required arguments: record_type, id")
    expect(AdminMcp::FrictionAnalyzer.analyze(calls)).to include(retries: 1, abandoned_attempts: 2)
  end

  it "initializes without Accept and returns an ID that legacy clients may send back" do
    %w[2025-06-18 2024-11-05].each do |version|
      mcp(rpc("initialize", { protocolVersion: version, capabilities: {}, clientInfo: { name: "spec", version: "1" } }))
      expect(response).to have_http_status(:ok)
      id = response.headers["Mcp-Session-Id"]
      expect(id).to be_present
      mcp(rpc("tools/list"), "Mcp-Session-Id" => id, "MCP-Protocol-Version" => version)
      expect(response).to have_http_status(:ok)
      expect(response.parsed_body.dig("result", "tools").pluck("name")).to include("get_usage_logs", "propose_server_improvement")
      expect(response.parsed_body.dig("result", "tools")).to all(include("inputSchema" => be_a(Hash), "annotations" => be_a(Hash)))
    end
  end

  it "rejects GET and exposes the initialization header to SSE-only browser clients" do
    get "/admin/mcp"
    expect(response).to have_http_status(:method_not_allowed)
    expect(response.headers["Allow"]).to eq("POST, DELETE")
    options "/admin/mcp", headers: { "Origin" => "https://inspector.example", "Access-Control-Request-Method" => "POST" }
    expect(response.headers.fetch("Access-Control-Allow-Methods").split(/,\s*/).map(&:upcase)).to eq(%w[GET POST DELETE OPTIONS])

    get "/admin/mcp", headers: { "Accept" => "text/event-stream;q=0" }
    expect(response).to have_http_status(:method_not_allowed)

    mcp(rpc("initialize", { protocolVersion: "2025-06-18", capabilities: {}, clientInfo: { name: "spec", version: "1" } }),
        "Accept" => "text/event-stream", "Origin" => "https://inspector.example")
    expect(response).to have_http_status(:ok)
    expect(response.media_type).to eq("text/event-stream")
    expect(response.body).to match(/\Aevent: message\ndata: \{.*\}\n\n\z/)
    expect(JSON.parse(response.body.lines.second.delete_prefix("data: ")).dig("result", "serverInfo", "name")).to eq("hcb-admin")
    expect(response.headers["Mcp-Session-Id"]).to be_present
    expect(response.headers["Access-Control-Expose-Headers"]).to match(/mcp-session-id/i)
  end

  it "lists every supported action and excludes prohibited capabilities" do
    mcp(rpc("tools/list"))
    actions = response.parsed_body.dig("result", "tools").find { |item| item["name"] == "request_actions" }
    names = actions.dig("inputSchema", "properties", "actions", "items", "properties", "action_name", "enum")
    expect(names).to match_array(AdminMcp::ActionRegistry::INTERNAL + AdminMcp::ActionRegistry::APPROVAL)
    expect(names).to include(*%w[lock_card unlock_card cancel_check refund_donation add_contract_comment unfreeze_organization update_event_name toggle_event_transparency void_invoice mark_invoice_paid])
    reference = actions.dig("inputSchema", "properties", "actions", "items", "properties", "parameters", "description")
    expect(reference).to include("approve_workspace: none", "reject_disbursement: none", "submit_check_deposit: column_id: string",
                                 "create_organization: name: string, unfreeze: boolean", "refund_donation: amount_cents: integer")
  end

  it "dispatches a legacy batch in order, drops notifications, and rejects empty batches" do
    mcp([rpc("tools/list", id: 7), rpc("notifications/initialized", id: nil), rpc("ping", id: 9)])
    expect(response).to have_http_status(:ok)
    expect(response.parsed_body.pluck("id")).to eq([7, 9])
    mcp([rpc("notifications/initialized", id: nil)])
    expect(response).to have_http_status(:accepted)
    mcp([])
    expect(response).to have_http_status(:bad_request)
  end

  it "returns absolute approval links for action and sensitive requests" do
    connection.update!(action_permissions: { "add_internal_comment" => "require_approval" })
    user.update!(birthday: Date.new(2000, 1, 2))
    event = create(:event)
    action = tool("request_actions", actions: [{ action_name: "add_internal_comment", target_type: "event", target_id: event.id, parameters: { content: "Review" } }], reason: "Test", idempotency_key: "action")
    sensitive = tool("request_sensitive_data_access", record_type: "user", id: user.id, fields: ["birthday"], reason: "Test", idempotency_key: "sensitive")
    [action, sensitive].each do |reply|
      data = reply.fetch("structuredContent")
      expect(data.fetch("approval_url")).to eq(admin_mcp_approval_url(data.fetch("batch_id")))
    end
  end

  it "logs invalid tool arguments and counts a pending batch once across idempotent requests" do
    bad = tool("list_records", record_type: "invalid", intent: "Investigate", sequence_id: "read")
    expect(bad).to include("isError" => true)
    expect(connection.tool_call_logs.sole).to have_attributes(
      tool_name: "list_records", intent: "Investigate", sequence_id: "read", status: "error", error_code: "invalid_argument"
    )
    connection.update!(action_permissions: { "add_internal_comment" => "require_approval" })
    event = create(:event)
    action = { action_name: "add_internal_comment", target_type: "event", target_id: event.id, parameters: { content: "Review" } }
    2.times { expect(tool("request_actions", actions: [action], reason: "Test", idempotency_key: "pending").dig("structuredContent", "status")).to eq("pending") }
    usage = tool("get_usage_logs").fetch("structuredContent")
    expect(usage.fetch("calls")).to include(a_hash_including("tool_name" => "list_records", "error_code" => "invalid_argument"))
    expect(usage.fetch("friction")).to include("abandoned_attempts" => 2, "pending_action_batches" => 1)
    AdminMcp::ActionBatch.reject!(connection.approval_batches.sole, user:, reason: "Not needed")
    expect(tool("get_usage_logs").dig("structuredContent", "friction")).to include("abandoned_attempts" => 1, "pending_action_batches" => 0)
  end

  it "summarizes retry, abandonment and chain signals and displays escaped capability gap details" do
    now = Time.current
    10.times do |index|
      connection.tool_call_logs.create!(user:, sequence_id: "long", tool_name: "get_record", status: "ok", created_at: now - 20.seconds + index.seconds)
    end
    connection.tool_call_logs.create!(user:, sequence_id: "abandoned", tool_name: "query_sql", status: "error", error_code: "invalid_argument")
    tool("report_capability_gap", goal: "<em>Review invoices</em>", missing_capability: "CSV export", workaround_attempted: "Ran SQL")
    other = AdminMcp::Connection.generate_for(user:, name: "Other connection").first
    other.tool_call_logs.create!(user:, tool_name: "private_call", status: "ok")

    usage = tool("get_usage_logs").fetch("structuredContent")
    expect(usage.fetch("friction")).to include("total_calls" => 12, "error_count" => 1, "error_rate_pct" => 8.3, "retries" => 0, "abandoned_attempts" => 1)
    expect(usage.dig("friction", "long_chains").sole).to include("sequence_id" => "long", "call_count" => 10)
    expect(usage.fetch("calls").pluck("tool_name")).not_to include("private_call")
    expect(usage.fetch("_untrusted_content_fields")).to include(*%w[intent goal missing_capability workaround_attempted arguments_redacted])
    expect(usage.fetch("capability_gaps").sole).to include("goal" => "<em>Review invoices</em>", "workaround_attempted" => "Ran SQL")
    sign_in(user)
    get admin_mcp_settings_path
    page = Nokogiri::HTML(response.body)
    expect(page.at_css("#friction-title").parent.text).to include("invalid_argument", "long (10)", "Abandoned attempts")
    gaps = page.at_css("#gaps-title").parent
    expect(gaps.text).to include("<em>Review invoices</em>", "CSV export", "Ran SQL")
    expect(gaps.at_css("em")).to be_nil
  end

  it "returns empty analytics and denies a pretending connection" do
    expect(tool("get_usage_logs").dig("structuredContent", "friction")).to include("total_calls" => 0, "error_rate_pct" => 0.0, "long_chains" => [])
    connection.update!(pretend_is_not_admin: true)
    expect(tool("get_usage_logs")).to include("isError" => true)
  end

  it "uses only the same sequence to determine whether an error was abandoned" do
    now = Time.current
    connection.tool_call_logs.create!(user:, sequence_id: "first", tool_name: "get_record", status: "error", created_at: now - 55.seconds)
    connection.tool_call_logs.create!(user:, sequence_id: "retry", tool_name: "get_record", status: "ok", created_at: now - 30.seconds)
    connection.tool_call_logs.create!(user:, sequence_id: "retry", tool_name: "get_record", status: "error", created_at: now - 32.seconds)
    connection.tool_call_logs.create!(user:, sequence_id: "later", tool_name: "get_record", status: "error", created_at: now - 15.seconds)
    connection.tool_call_logs.create!(user:, sequence_id: "old", tool_name: "ping", status: "error", created_at: now - 2.minutes)
    connection.tool_call_logs.create!(user:, tool_name: "ping", status: "ok", created_at: now)
    other = AdminMcp::Connection.generate_for(user:, name: "Other connection").first
    other.tool_call_logs.create!(user:, tool_name: "get_record", status: "ok", created_at: now)

    summary = AdminMcp::FrictionAnalyzer.analyze(AdminMcp::ToolCallLog.where(user:))
    expect(summary).to include(retries: 1, abandoned_attempts: 3)
  end

  it "counts a quick retry after an error rather than repeated successful calls" do
    now = Time.current
    connection.tool_call_logs.create!(user:, sequence_id: "review", tool_name: "get_record", status: "error", error_code: "not_found",
                                      arguments_redacted: { record_type: "event", id: 123 }, created_at: now - 0.088.seconds)
    3.times do |index|
      connection.tool_call_logs.create!(user:, sequence_id: "review", tool_name: "get_record", status: "ok",
                                        arguments_redacted: { record_type: "event", id: 123 }, created_at: now + index.seconds)
    end
    expect(AdminMcp::FrictionAnalyzer.analyze(connection.tool_call_logs)).to include(retries: 1)
  end

  it "logs inferred intents for omitted or blank intents and preserves a supplied intent" do
    tool("whoami")
    tool("whoami", intent: "   ")
    tool("whoami", intent: "Verify access before review")
    event = create(:event)
    tool("request_actions", actions: [{ action_name: "add_internal_comment", target_type: "event", target_id: event.id, parameters: { content: "Review" } }],
                            reason: "Test intent", idempotency_key: "infer-intent")

    expect(connection.tool_call_logs.order(:id).pluck(:intent)).to eq(
      ["Check agent identity and permissions", "Check agent identity and permissions", "Verify access before review", "Request actions: add_internal_comment"]
    )
  end

  it "only records the human's review of a proposal citing this connection's logs" do
    tool("report_capability_gap", goal: "Review invoices", missing_capability: "CSV export")
    evidence = connection.tool_call_logs.sole
    proposal = { title: "<strong>Export aid</strong>", proposed_change: "Add a CSV export", reason: "Reduce retries", idempotency_key: "proposal" }
    expect(tool("propose_server_improvement", **proposal, evidence_log_ids: [evidence.id + 1000])).to include("isError" => true)
    result = tool("propose_server_improvement", **proposal, evidence_log_ids: [evidence.id]).fetch("structuredContent")
    batch = connection.approval_batches.find(result.fetch("batch_id"))
    expect(batch).to have_attributes(kind: "server_improvement", status: "pending")
    expect(connection.audit_logs).to be_empty
    expect(tool("propose_server_improvement", **proposal, evidence_log_ids: [evidence.id]).dig("structuredContent", "batch_id")).to eq(batch.id)

    sign_in(user)
    get admin_mcp_settings_path
    link = Nokogiri::HTML(response.body).at_css("#proposals-title + ul a")
    expect(link["href"]).to eq(admin_mcp_approval_path(batch))
    expect(link.text).to eq(proposal.fetch(:title))
    expect(link.at_css("strong")).to be_nil

    sign_in(create(:user))
    get admin_mcp_approval_path(batch)
    expect(response).not_to have_http_status(:ok)
    reviewer = create(:user, :make_admin)
    sign_in(reviewer)
    get admin_mcp_approval_path(batch)
    expect(response.body).to include("&lt;strong&gt;Export aid&lt;/strong&gt;", "does not change code")
    post approve_admin_mcp_approval_path(batch)
    expect(batch.reload).to have_attributes(status: "approved", approved_by_user: reviewer)
    expect(batch.items.sole.result).to include("outcome" => "reviewed_not_applied")
    expect(connection.audit_logs.sole).to have_attributes(action_name: "review_server_improvement", approved_by_user: reviewer, reversible: false)
    sign_in(user)
    get admin_mcp_settings_path
    expect(Nokogiri::HTML(response.body).at_css("#proposals-title").parent.text).to include("No pending proposals.")
  end
end
