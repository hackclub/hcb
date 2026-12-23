# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Admin MCP read and SQL tools", type: :request do
  let(:user) { create(:user, access_level: :admin) }
  let(:credentials) { AdminMcp::Connection.generate_for(user:, name: "Test agent") }
  let(:connection) { credentials.first }

  def tool(name, **arguments)
    headers = {
      "Content-Type"  => "application/json",
      "Accept"        => "application/json, text/event-stream",
      "Authorization" => "Bearer #{credentials.last}",
    }
    params = { jsonrpc: "2.0", id: 1, method: "tools/call", params: { name:, arguments: } }.to_json
    post("/admin/mcp", params:, headers:)
    expect(response).to have_http_status(:ok)
    body = response.parsed_body
    expect(body).to have_key("result"), body.inspect
    body.fetch("result")
  end

  def run_tool(name, **arguments)
    result = tool(name, **arguments)
    expect(result.fetch("isError")).to(be(false), result.inspect)
    result.fetch("structuredContent")
  end

  it "lists readable records with search, pagination, dashboard links, and content labels" do
    event = create(:event, name: "Robot workshop", description: "Build robots")
    later_event = create(:event, name: "Robot camp")
    create(:event, name: "Other club")

    page = run_tool("list_records", record_type: "event", query: "Robot", limit: 1)
    expect(page).to include("total_count" => 2, "returned_count" => 1, "truncated" => true, "next_offset" => 1)
    expect(page.fetch("how_to_get_rest")).to include("offset: 1")
    expect(page.fetch("records").sole).to include("record_type" => "event", "id" => later_event.id, "url" => event_path(later_event))

    page = run_tool("list_records", record_type: "event", query: "Robot", offset: 1)
    summary = page.fetch("records").sole
    expect(summary).to include("id" => event.id, "description" => "Build robots", "_hidden_fields" => { "address" => nil })
    expect(summary.fetch("_untrusted_content_fields")).to include("description")
    expect(page).to include("next_offset" => nil, "truncated" => false)
    expect(run_tool("list_records", record_type: "event", query: "No matching org")).to include("records" => [], "total_count" => 0)
  end

  it "bundles both transfer organizations, history, and provenance of MCP comments" do
    source = create(:event, description: "Build robots")
    destination = create(:event, description: "Teach electronics")
    previous = create(:disbursement, source_event: source, event: destination)
    transfer = create(:disbursement, :pending, source_event: source, event: destination)
    mcp_comment = create(:comment, commentable: transfer)
    manual_comment = create(:comment, commentable: transfer)
    AdminMcp::AuditLog.create!(connection:, user:, action_name: "add_internal_note", target_type: "Comment", target_id: mcp_comment.id)

    detail = run_tool("get_record", record_type: "disbursement", id: transfer.id)
    expect(detail).to include("url" => disbursement_path(transfer), "memo" => transfer.name)
    expect(detail.fetch("_untrusted_content_fields")).to include("memo", "comments", "source_event")
    expect(detail.fetch("source_event")).to include("description" => "Build robots", "balance_cents" => 0, "recent_activity_count" => 0)
    expect(detail.fetch("destination_event")).to include("description" => "Teach electronics")
    expect(detail.fetch("transfer_history").pluck("id")).to eq([previous.id])
    expect(detail.fetch("comments")).to contain_exactly(
      a_hash_including("id" => mcp_comment.id, "added_by_mcp" => true),
      a_hash_including("id" => manual_comment.id, "added_by_mcp" => false)
    )
  end

  it "bundles ACH and organization context with hidden bank details and returns authorized queue items" do
    event = create(:event, :with_positive_balance)
    transfer = create(:ach_transfer, event:, creator: user)
    comment = create(:comment, commentable: transfer)

    detail = run_tool("get_record", record_type: "ach_transfer", id: transfer.id)
    expect(detail).to include("url" => ach_transfer_path(transfer), "approval_attempts" => [])
    expect(detail.fetch("creator")).to include("id" => user.id)
    expect(detail.fetch("comments").pluck("id")).to eq([comment.id])
    expect(detail.fetch("_hidden_fields").fetch("account_number")).to include("_hidden" => true, "reason" => "sensitive_data_requires_approval")
    expect(detail).not_to have_key("account_number")

    organization = run_tool("get_record", record_type: "event", id: event.id)
    expect(organization).to include("pending_transfer_count" => 1, "recent_transactions_total_count" => 1)
    expect(organization.fetch("recent_transactions").sole).to include("record_type" => "canonical_transaction", "amount_cents" => 100_000)
    expect(run_tool("triage_queue", limit: 1).fetch("records").sole).to include("url" => ach_transfer_path(transfer))
  end

  it "drops staff reads while pretending and applies record scopes independently of role" do
    event = create(:event)
    other_event = create(:event)
    create(:organizer_position, user:, event:)
    connection.update!(pretend_is_not_admin: true)

    expect(run_tool("list_records", record_type: "event").fetch("records").pluck("id")).to eq([event.id])
    expect(tool("get_record", record_type: "event", id: other_event.id)).to include("isError" => true)
    expect(tool("query_sql", sql: "SELECT COUNT(*) FROM events")).to include("isError" => true)

    connection.update!(pretend_is_not_admin: false, scoped_records: { event_ids: [other_event.id] })
    expect(run_tool("list_records", record_type: "event").fetch("records").pluck("id")).to eq([other_event.id])
    expect(tool("query_sql", sql: "SELECT COUNT(*) FROM events")).to include("isError" => true)
  end

  it "runs aggregate SQL over curated tables and caps and filters its output" do
    schema = run_tool("list_sql_schema").fetch("tables")
    expect(schema).not_to have_key("api_tokens")
    expect(schema.fetch("users")).not_to include("birthday_ciphertext", "phone_number")
    expect(schema.fetch("ach_transfers")).not_to include("routing_number_ciphertext")

    data = run_tool("query_sql", sql: "SELECT COUNT(*) AS total, aasm_state FROM events GROUP BY aasm_state ORDER BY total DESC;")
    expect(data).to include("columns" => %w[total aasm_state], "truncated" => false)
    data = run_tool("query_sql", sql: "SELECT 1 AS total, 'fake' AS api_key UNION ALL SELECT 2, 'fake'", max_rows: 1)
    expect(data).to include("columns" => ["total"], "rows" => [[1]], "row_count" => 1, "truncated" => true)
  end

  it "rejects writes, credential relations, sensitive columns, and non-reporting SQL" do
    [
      "DELETE FROM events", "UPDATE users SET access_level = 2", "SELECT 1; SELECT 2",
      "SELECT COUNT(*) FROM api_tokens", "SELECT COUNT(*) FROM public.events",
      "SELECT id FROM users WHERE birthday_ciphertext IS NOT NULL", "SELECT pg_sleep(9)",
      "WITH updated AS (DELETE FROM events RETURNING id) SELECT id FROM updated",
      "SELECT id INTO new_table FROM events", "SELECT id FROM events FOR UPDATE",
    ].each do |sql|
      expect(tool("query_sql", sql:)).to include("isError" => true), sql
    end
  end

  it "releases only approved sensitive fields and audits the disclosure without storing values" do
    birthday = Date.new(2000, 1, 1)
    user.update!(birthday:)
    args = { record_type: "user", id: user.id, fields: ["birthday"], reason: "Verify profile", idempotency_key: "profile-check" }
    detail = run_tool("get_record", record_type: "user", id: user.id)
    expect(detail.fetch("_hidden_fields").fetch("birthday")).to include("_hidden" => true, "request_tool" => "request_sensitive_data_access")
    result = run_tool("request_sensitive_data_access", **args)
    batch = connection.approval_batches.find(result.fetch("batch_id"))
    expect(result).to include("status" => "pending", "approval_url" => "/admin/mcp/approvals/#{batch.id}")
    expect(run_tool("request_sensitive_data_access", **args)).to eq(result)
    expect(tool("get_sensitive_data", batch_id: batch.id)).to include("isError" => true)
    expect(tool("request_sensitive_data_access", **args.merge(fields: ["session_token"]))).to include("isError" => true)

    batch.update!(status: :approved, approved_by_user: user)
    data = run_tool("get_sensitive_data", batch_id: batch.id)
    expect(data.fetch("fields")).to eq("birthday" => birthday.iso8601)
    expect(connection.audit_logs.sole).to have_attributes(
      action_name: "get_sensitive_data", approval_item: batch.items.sole, approved_by_user: user,
      before_state: {}, after_state: {}, metadata: { "fields" => ["birthday"] }
    )

    batch.items.sole.update!(parameters: { "record_type" => "user", "fields" => ["session_token"] })
    expect(tool("get_sensitive_data", batch_id: batch.id)).to include("isError" => true)
  end
end
