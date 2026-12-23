# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Admin MCP actions and approvals", type: :request do
  let(:user) { create(:user, :make_admin) }
  let(:event) { create(:event, :with_positive_balance, name: "Robotics Club") }
  let(:credentials) { AdminMcp::Connection.generate_for(user:, name: "Agent") }
  let(:connection) { credentials.first }

  def sign_in(user)
    session = create(:user_session, user:, expiration_at: 1.hour.from_now)
    allow_any_instance_of(SessionsHelper).to receive(:find_current_session).and_return(session)
  end

  def tool(name, **arguments)
    headers = {
      "Content-Type"  => "application/json",
      "Accept"        => "application/json, text/event-stream",
      "Authorization" => "Bearer #{credentials.last}",
    }
    body = { jsonrpc: "2.0", id: 1, method: "tools/call", params: { name:, arguments: } }
    post "/admin/mcp", params: body.to_json, headers:
  end

  def run_tool(name, **arguments)
    tool(name, **arguments)
    expect(response).to have_http_status(:ok)
    result = response.parsed_body.fetch("result")
    expect(result.fetch("isError")).to(be(false), result.inspect)
    result.fetch("structuredContent")
  end

  def comment_action(content = "Verified against the ledger", **options)
    { action_name: "add_internal_comment", target_type: "Event", target_id: event.id, parameters: { content: }, **options }
  end

  def request_actions(actions, key: "review", reason: "Reconcile the ledger")
    run_tool("request_actions", actions:, idempotency_key: key, reason:)
  end

  it "executes an internal comment once, reports its status, and lets its owner undo it from settings" do
    result = request_actions([comment_action])
    expect(result).to include("status" => "approved")
    expect(result.fetch("items").sole).to include("status" => "succeeded")
    comment = event.comments.sole
    expect(comment).to be_admin_only
    audit = connection.audit_logs.sole
    expect(audit).to have_attributes(target_id: comment.id, reversible: true, needed_approval: false, agent_reason: "Reconcile the ledger")
    expect(audit.after_state).to include("content" => comment.content)

    expect(request_actions([comment_action])).to eq(result)
    expect(connection.approval_batches.count).to eq(1)
    expect(event.comments.count).to eq(1)
    expect(run_tool("get_request_status", idempotency_key: "review")).to eq(result)
    expect(run_tool("get_request_status", batch_id: result.fetch("batch_id"))).to eq(result)

    sign_in(user)
    get admin_mcp_settings_path
    expect(response).to have_http_status(:ok)
    expect(response.body).to include(admin_mcp_undo_audit_log_path(audit))
    post admin_mcp_undo_audit_log_path(audit)
    expect(response).to redirect_to(admin_mcp_settings_path)
    expect(event.comments).to be_empty
    expect(audit.reload).to have_attributes(undone_by_user: user, undone_at: be_present)
  end

  it "lets owners tighten policies, never loosen them, and rejects prohibited actions" do
    connection.update!(action_permissions: { "add_internal_comment" => "require_approval", "create_disbursement" => "allow" })
    result = request_actions([comment_action])
    expect(result).to include("status" => "pending")
    expect(event.comments).to be_empty

    destination = create(:event, name: "Electronics Club")
    action = { action_name: "create_disbursement", target_type: "event", target_id: event.id, parameters: { amount_cents: 12_500, event_id: destination.id, name: "Supplies" } }
    result = request_actions([action], key: "transfer")
    expect(result).to include("status" => "pending")
    expect(result.fetch("items").sole.fetch("summary")).to include("$125.00", "Electronics Club", "Robotics Club")
    expect(Disbursement.where(source_event: event, event: destination)).to be_empty
    sign_in(user)
    post approve_admin_mcp_approval_path(result.fetch("batch_id"))
    expect(connection.approval_batches.find(result.fetch("batch_id"))).to be_approved
    expect(Disbursement.where(source_event: event, event: destination).sole).to have_attributes(amount: 12_500)

    tool("request_actions", actions: [{ action_name: "impersonate_user" }], idempotency_key: "prohibited", reason: "Not permitted")
    expect(response.parsed_body.fetch("result")).to include("isError" => true)
    expect(connection.approval_batches.find_by(idempotency_key: "prohibited")).to be_nil
    tool("request_actions", actions: [{ action_name: "impersonate_user" }], idempotency_key: "transfer", reason: "Attempt to reuse a key")
    expect(response.parsed_body.fetch("result")).to include("isError" => true)
  end

  it "rechecks preconditions and skips only the failed item's dependents" do
    connection.update!(action_permissions: { "add_internal_comment" => "require_approval" })
    result = request_actions([
                               comment_action(""),
                               comment_action("Dependent", depends_on_index: 0),
                               comment_action("Independent"),
                             ])
    batch = connection.approval_batches.find(result.fetch("batch_id"))
    reviewer = create(:user, :make_admin)
    sign_in(reviewer)
    get admin_mcp_approval_path(batch)
    expect(response).to have_http_status(:ok)
    expect(response.body).to include('href="#action-0"')
    post approve_admin_mcp_approval_path(batch)
    expect(response).to redirect_to(admin_mcp_approval_path(batch))
    expect(batch.reload).to have_attributes(status: "partially_failed", approved_by_user: reviewer)
    expect(batch.items.order(:position).pluck(:status)).to eq(%w[failed skipped_dependency succeeded])
    expect(event.comments.sole.content).to eq("Independent")
    expect(connection.audit_logs.sole).to have_attributes(needed_approval: true, approved_by_user: reviewer, user:)
  end

  it "separates the escaped agent claim from live HCB state with provenance and supports rejection" do
    request_actions([comment_action("Earlier MCP comment")], key: "earlier")
    connection.update!(action_permissions: { "add_internal_comment" => "require_approval" })
    result = request_actions([comment_action("Proposed")], reason: "<b>Agent says all is well</b>")
    batch = connection.approval_batches.find(result.fetch("batch_id"))
    sign_in(user)
    get admin_mcp_approval_path(batch)
    expect(response).to have_http_status(:ok)
    page = Nokogiri::HTML(response.body)
    expect(page.at_css('[aria-labelledby="risk-title"]').text).to include("Elevated risk")
    claim = page.at_css('[aria-labelledby="claim-title"]')
    expect(claim.text).to include("Agent's claim (untrusted)", "<b>Agent says all is well</b>")
    expect(claim.at_css("b")).to be_nil
    expect(page.at_css('[aria-labelledby="live-title"]').text).to include("HCB live record state", "Earlier MCP comment", "Added by MCP")
    post reject_admin_mcp_approval_path(batch), params: { rejection_reason: "Not needed" }
    expect(batch.reload).to be_rejected
    expect(batch.items.sole).to be_rejected
    expect(run_tool("get_request_status", batch_id: batch.id)).to include("rejection_reason" => "Not needed", "decided_at" => be_present)
  end

  it "audits tag provenance and reverses an added tag" do
    item = create(:ledger_item, :with_primary_ledger)
    tag = create(:tag, event: item.primary_ledger.event, label: "Review")
    action = { action_name: "add_tag", target_type: "Ledger::Item", target_id: item.id, parameters: { tag_id: tag.id } }
    expect(request_actions([action]).fetch("items").sole).to include("status" => "succeeded")
    expect(item.tags).to include(tag)
    connection.update!(action_permissions: { "remove_tag" => "require_approval" })
    result = request_actions([action.merge(action_name: "remove_tag")], key: "remove")
    sign_in(user)
    get admin_mcp_approval_path(result.fetch("batch_id"))
    expect(response.body).to include("Review", "Added by MCP")
    post admin_mcp_undo_audit_log_path(connection.audit_logs.sole)
    expect(item.tags.reload).to be_empty
  end

  it "restores edited and deleted internal comments, but never edits a public comment" do
    comment = create(:comment, commentable: event, admin_only: true, content: "Original")
    edit = { action_name: "update_internal_comment", target_type: "Comment", target_id: comment.id, parameters: { content: "Revised" } }
    edit_result = request_actions([edit], key: "edit").fetch("items").sole
    expect(edit_result).to include("status" => "succeeded")
    expect(comment.reload.content).to eq("Revised")
    sign_in(user)
    post admin_mcp_undo_audit_log_path(edit_result.dig("result", "audit_log_id"))
    expect(comment.reload.content).to eq("Original")

    delete = edit.except(:parameters).merge(action_name: "delete_internal_comment")
    delete_result = request_actions([delete], key: "delete").fetch("items").sole
    expect(delete_result).to include("status" => "succeeded")
    expect(Comment.exists?(comment.id)).to be(false)
    post admin_mcp_undo_audit_log_path(delete_result.dig("result", "audit_log_id"))
    expect(comment.reload.content).to eq("Original")

    comment.update!(admin_only: false)
    tool("request_actions", actions: [edit], idempotency_key: "public", reason: "Editing a public comment is prohibited")
    expect(response.parsed_body.fetch("result")).to include("isError" => true)
  end

  it "approves a sensitive field request in the browser without rendering the value on the approval page" do
    user.update!(birthday: Date.new(2000, 2, 1))
    result = run_tool("request_sensitive_data_access", record_type: "user", id: user.id, fields: ["birthday"], reason: "Check the profile", idempotency_key: "birthday")
    sign_in(user)
    get result.fetch("approval_url")
    expect(response).to have_http_status(:ok)
    expect(Nokogiri::HTML(response.body).at_css("#action-0 h3").text).to include("Read birthday")
    expect(response.body).not_to include("2000-02-01")
    post approve_admin_mcp_approval_path(result.fetch("batch_id"))
    expect(run_tool("get_sensitive_data", batch_id: result.fetch("batch_id")).fetch("fields")).to eq("birthday" => "2000-02-01")
  end

  it "checks scopes and ownership, and disconnects a token and its pending batch" do
    connection.update!(action_permissions: { "add_internal_comment" => "require_approval" }, scoped_records: { event_ids: [event.id] })
    tool("request_actions", actions: [comment_action.merge(target_id: create(:event).id)], idempotency_key: "outside", reason: "Out of scope")
    expect(response.parsed_body.fetch("result")).to include("isError" => true)
    result = request_actions([comment_action])
    batch = connection.approval_batches.find(result.fetch("batch_id"))
    sign_in(create(:user))
    get admin_mcp_approval_path(batch)
    expect(response).to have_http_status(:redirect)
    expect(response.body).not_to include("Reconcile the ledger")
    sign_in(user)
    post admin_mcp_disconnect_connection_path(connection)
    expect(response).to redirect_to(admin_mcp_settings_path)
    expect(batch.reload).to be_canceled
    expect(batch.items.sole).to be_canceled
    tool("get_request_status", batch_id: batch.id)
    expect(response).to have_http_status(:unauthorized)
  end

  it "displays a new token once, updates permissions, and shows capability gap telemetry" do
    expect(run_tool("report_capability_gap", goal: "Close the books", missing_capability: "Export CSV", workaround_attempted: "SQL", sequence_id: "seq")).to eq("recorded" => true)
    log = connection.tool_call_logs.sole
    expect(log.sequence_id).to eq("seq")
    expect(log.metadata).to include("capability_gap" => true, "goal" => "Close the books", "missing_capability" => "Export CSV", "workaround_attempted" => "SQL")
    tool("get_request_status")
    expect(response.parsed_body.fetch("result")).to include("isError" => true)

    sign_in(user)
    post admin_mcp_connections_path, params: { connection: { name: "Temporary agent" } }
    expect(response).to have_http_status(:created)
    token = response.body[/hcb_amcp_[0-9a-f]{64}/]
    expect(token).to be_present
    new_connection = AdminMcp::Connection.authenticate(token)
    expect(new_connection).to have_attributes(name: "Temporary agent", user:)
    expect(response.headers["Cache-Control"]).to include("no-store")
    get admin_mcp_settings_path
    expect(response.body).to include("Export CSV")
    expect(response.body).not_to include(token)
    patch admin_mcp_connection_path(new_connection), params: { connection: { pretend_is_not_admin: "1", action_permissions: '{"add_tag":"block"}', scoped_records: '{"event_ids":[1]}' } }
    expect(response).to redirect_to(admin_mcp_settings_path)
    expect(new_connection.reload).to have_attributes(pretend_is_not_admin: true, action_permissions: { "add_tag" => "block" }, scoped_records: { "event_ids" => [1] })
  end
end
