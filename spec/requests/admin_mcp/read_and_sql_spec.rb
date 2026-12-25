# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Admin MCP read and SQL tools", type: :request do
  before(:context) do
    ActiveRecord::Base.connection_pool.with_connection do |connection|
      AdminMcp::SqlBoundary.install!(connection)
    end
  end

  let(:user) { create(:user, access_level: :admin) }
  let(:credentials) { AdminMcp::Connection.generate_for(user:, name: "Test agent") }
  let(:connection) { credentials.first }

  def rpc(method, params: {})
    headers = {
      "Content-Type"  => "application/json",
      "Accept"        => "application/json, text/event-stream",
      "Authorization" => "Bearer #{credentials.last}",
    }
    body = { jsonrpc: "2.0", id: 1, method:, params: }.to_json
    post("/admin/mcp", params: body, headers:)
    expect(response).to have_http_status(:ok)
    response.parsed_body
  end

  def tool(name, **arguments)
    body = rpc("tools/call", params: { name:, arguments: })
    expect(body).to have_key("result"), body.inspect
    body.fetch("result")
  end

  def resource(uri)
    rpc("resources/read", params: { uri: }).fetch("result").fetch("contents").sole.then do |content|
      expect(content).to include("uri" => uri, "mimeType" => "application/json")
      JSON.parse(content.fetch("text"))
    end
  end

  it "reports the full visible disbursement count when pending money is capped" do
    uri = "hcb://money-movement/pending"
    expect(resource(uri)).to include("disbursements_total_count" => 0, "disbursements_truncated" => false)
    source = create(:event, :with_positive_balance)
    destination = create(:event)
    create_list(:disbursement, 21, :pending, source_event: source, event: destination)
    expect(resource(uri)).to include("disbursements_total_count" => 21, "disbursements_truncated" => true,
                                     "disbursements" => have_attributes(size: 20))
    connection.update!(scoped_records: { event_ids: [create(:event).id] })
    expect(resource(uri)).to include("disbursements_total_count" => 0, "disbursements" => [])
  end

  it "filters tool arguments in Rails request logging without changing the executed request" do
    logged = nil
    subscriber = ActiveSupport::Notifications.subscribe("start_processing.action_controller") { |event| logged = event.payload }
    event = create(:event)
    expect(run_tool("list_records", record_type: "event", query: event.name).fetch("records").pluck("id")).to eq([event.id])
    expect(logged[:params].dig("params", "arguments")).to eq("[FILTERED]")
  ensure
    ActiveSupport::Notifications.unsubscribe(subscriber)
  end

  it "marks a reviewer hidden by an event scope" do
    event = create(:event)
    report = create(:reimbursement_report, event:)
    expect(run_tool("get_record", record_type: "reimbursement_report", id: report.id).fetch("_hidden_fields")).not_to have_key("reviewer")
    reviewer = create(:user)
    report.update_columns(reviewer_id: reviewer.id)
    expect(run_tool("get_record", record_type: "reimbursement_report", id: report.id)).to include("reviewer" => a_hash_including("id" => reviewer.id))
    connection.update!(scoped_records: { event_ids: [event.id] })
    detail = run_tool("get_record", record_type: "reimbursement_report", id: report.id)
    expect(detail).to include("reviewer" => nil)
    expect(detail.dig("_hidden_fields", "reviewer", "reason")).to eq("out_of_scope")
  end

  it "shares only requested bank details after approval" do
    event = create(:event)
    allow(ColumnService).to receive(:post).and_return({ "id" => "test-account", "account_number" => "1234567890",
                                                       "routing_number" => "110000000", "bic" => "EXAMPLE1"
})
    event.create_column_account_number!
    detail = run_tool("get_record", record_type: "event", id: event.id)
    expect(detail).not_to have_key("bank_details")
    expect(detail.dig("_hidden_fields", "bank_details", "reason")).to eq("sensitive_data_requires_approval")
    batch_id = run_tool("request_sensitive_data_access", record_type: "event", id: event.id, fields: ["bank_details"],
                                                        reason: "Verify payment instructions", idempotency_key: "bank-details").fetch("batch_id")
    expect(tool("get_sensitive_data", batch_id:)).to include("isError" => true)
    connection.approval_batches.find(batch_id).update!(status: :approved, approved_by_user: user)
    expect(run_tool("get_sensitive_data", batch_id:)).to include(
      "fields"                    => { "bank_details" => { "account_number" => "1234567890", "routing_number" => "110000000", "bic_code" => "EXAMPLE1" } },
      "_untrusted_content_fields" => ["bank_details"]
    )
  end

  def run_tool(name, **arguments)
    result = tool(name, **arguments)
    expect(result.fetch("isError")).to(be(false), result.inspect)
    result.fetch("structuredContent")
  end

  it "reports dashboard event totals and hides staff-only fundraising and review data from readers" do
    event = create(:event, :with_positive_balance, is_public: true)
    args = { record_type: "event", id: event.id }
    expect(run_tool("get_record", **args)).to include(
      "total_raised_cents" => event.total_raised.to_i, "available_balance_cents" => event.balance_available_v2_cents,
      "total_revenue_cents" => event.ledger.revenue_cents, "total_expenses_cents" => event.ledger.expenses_cents
    )
    connection.update!(pretend_is_not_admin: true)
    detail = run_tool("get_record", **args)
    expect(detail).to include("available_balance_cents" => event.balance_available_v2_cents)
    expect(detail).not_to have_key("total_raised_cents")
    expect(detail.dig("_hidden_fields", "total_raised_cents", "reason")).to eq("not_authorized")
    expect(detail.dig("_hidden_fields", "contractors_pending_review_count", "reason")).to eq("not_authorized")
  end

  it "counts submitted contractor invoices only for a reviewer" do
    event = create(:event, plan: Event::Plan::Internal.new)
    position = create(:payroll_position, payee: create(:payee, event:))
    Payroll::Invoice.insert_all!([{ payroll_position_id: position.id, name: "Pending review", amount_cents: 500, aasm_state: "submitted" }])
    expect(run_tool("get_record", record_type: "event", id: event.id)).to include("contractors_pending_review_count" => 1)
  end

  it "shows card charge chart fields and hides shipping details" do
    event = create(:event)
    card = create(:stripe_card, event:, name: "Test card", stripe_shipping_address_line1: "10 Example Road")
    charge = create(:card_charge, raw_pending_stripe_transaction: nil, stripe_card: card, merchant_network_id: "test_merchant", merchant_category: "eating_places_restaurants")
    allow(YellowPages::Merchant).to receive(:lookup).with(network_id: "test_merchant").and_return(double(name: "Example Merchant"))
    item = create(:ledger_item, linked_object: charge)
    Ledger::Mapping.create!(ledger: event.ledger, ledger_item: item, on_primary_ledger: true)
    expect(run_tool("get_record", record_type: "ledger_item", id: item.id)).to include("merchant_name" => "Example Merchant", "category" => "Food")
    args = { record_type: "stripe_card", id: card.id }
    detail = run_tool("get_record", **args)
    expect(detail).to include("name" => "Test card")
    expect(detail).not_to have_key("shipping_address")
    expect(detail.dig("_hidden_fields", "shipping_address", "reason")).to eq("available_in_dashboard_only")

    create(:organizer_position, event:, user:)
    connection.update!(pretend_is_not_admin: true)
    expect(run_tool("get_record", **args).dig("_hidden_fields", "shipping_address", "reason")).to eq("not_authorized")
  end

  it "returns dashboard user sections with only authorized, in-scope projections" do
    target = create(:user)
    event = create(:event)
    create(:organizer_position, user: target, event:)
    create(:organizer_position, user:, event:)
    payout_method = create(:legal_entity_payout_method, legal_entity: target.personal_legal_entity, name: "Test payout")
    payee = create(:payee, legal_entity: target.personal_legal_entity, event:)
    payment = create(:payment, payee:)
    report = create(:reimbursement_report, user: target, event:)
    card = EmburseCard.create!(user: target, event:, full_name: target.name, last_four: "1234", expiration_month: 12,
                               expiration_year: 2030, emburse_id: "01234567-89ab-cdef-0123-456789abcdef", address: "Example Road")
    args = { record_type: "user", id: target.id }
    expect(run_tool("get_record", **args)).to include(
      "emburse_cards" => [{ "id" => card.id, "last4" => "1234" }],
      "payments_received" => [{ "id" => payment.id, "purpose" => payment.purpose, "amount_cents" => payment.amount_cents, "status_label" => payment.state_text }],
      "reimbursement_report_links" => [a_hash_including("id" => report.id, "name" => report.name)],
      "feature_previews" => { "sudo_mode_2015_07_21" => false }, "discord_linked" => false,
      "comment_notifications" => target.comment_notifications, "session_validity_preference" => target.session_validity_preference,
      "payout_methods" => [{ "id" => payout_method.id, "name" => "Test payout" }]
    )
    connection.update!(scoped_records: { user_ids: [target.id] })
    expect(run_tool("get_record", **args)).to include("emburse_cards" => [], "payments_received" => [], "reimbursement_report_links" => [])
    connection.update!(scoped_records: {}, pretend_is_not_admin: true)
    detail = run_tool("get_record", **args)
    expect(detail.keys & %w[created_at audit_history transfer_limit emburse_cards payments_received payout_methods]).to be_empty
    expect(detail.fetch("_hidden_fields")).to include(*%w[created_at audit_history transfer_limit])
  end

  it "shows a staff user's invoice section without exposing invoices outside the connection scope" do
    target = create(:user)
    other = create(:user)
    event = create(:event)
    invoice = create(:invoice, creator: target, sponsor: create(:sponsor, event:, skip_stripe_sync: true))
    create(:invoice, creator: other, sponsor: invoice.sponsor)
    args = { record_type: "user", id: target.id }

    expected_invoice = { "id" => invoice.id, "amount_cents" => invoice.total, "status_label" => invoice.state_text }
    expect(run_tool("get_record", **args).fetch("invoices")).to eq([expected_invoice])
    expect(run_tool("get_record", record_type: "user", id: other.id).fetch("invoices").size).to eq(1)
    expect(run_tool("get_record", record_type: "user", id: user.id)).to include("invoices" => [])
    connection.update!(scoped_records: { user_ids: [target.id] })
    expect(run_tool("get_record", **args)).to include("invoices" => [])
    connection.update!(scoped_records: { user_ids: [target.id], event_ids: [event.id] })
    expect(run_tool("get_record", **args).fetch("invoices").pluck("id")).to eq([invoice.id])

    connection.update!(scoped_records: {}, pretend_is_not_admin: true)
    detail = run_tool("get_record", record_type: "user", id: user.id)
    expect(detail).not_to have_key("invoices")
    expect(detail.dig("_hidden_fields", "invoices", "reason")).to eq("not_authorized")
  end

  it "runs reporting under a limited database role and accepts supported literal fields" do
    expect(run_tool("query_sql", sql: "SELECT 1")).to include("rows" => [[1]])
    expect(run_tool("query_sql", sql: "SELECT count(*) FROM events").fetch("rows").sole.sole).to be_a(Integer)
    expect(run_tool("query_sql", sql: "SELECT ('test'::text).length, (row(1,'a')).f1")).to include("rows" => [[4, 1]])
    expect(tool("query_sql", sql: "SELECT (row(1,'a')).f3")).to include("isError" => true)
  end

  it "counts only non-deleted organizations in both reporting and the metrics resource" do
    uri = "hcb://metrics/summary"
    expect(resource(uri)).to include("visible_event_count" => 0)
    event = create(:event, is_public: false)
    deleted = create(:event, is_public: true)
    deleted.update_columns(deleted_at: Time.current)

    expect(resource(uri)).to include("visible_event_count" => 1)
    expect(ApplicationRecord.connection.select_values("SELECT id FROM admin_mcp_sql.events ORDER BY id")).to eq([event.id])
    expect(tool("get_record", record_type: "event", id: deleted.id)).to include("isError" => true)

    connection.update!(scoped_records: { event_ids: [deleted.id] })
    expect(resource(uri)).to include("visible_event_count" => 0)
  end

  it "accepts curated composite fields and the allowlisted reporting functions" do
    expect(run_tool("query_sql", sql: "SELECT pg_typeof(1)::text, pg_column_size(1)").fetch("rows")).to eq([["integer", 4]])
    expect(run_tool("query_sql", sql: "SELECT (json_populate_record(NULL::admin_mcp_sql.events, '{\"name\":\"Example\"}')).name").fetch("rows")).to eq([["Example"]])
    expect(run_tool("query_sql", sql: "SELECT (e).name FROM admin_mcp_sql.events e JOIN announcements a ON a.event_id = e.id WHERE false")).to include("rows" => [])
    expect(run_tool("query_sql", sql: "SELECT * FROM admin_mcp_sql.events WHERE false").fetch("_projection_notice")).to include("Omitted reporting columns", "events:")
  end

  it "bounds both individual SQL rows and the combined result without breaking empty results" do
    expect(run_tool("query_sql", sql: "SELECT repeat('x', 10) WHERE false")).to include("rows" => [])
    expect(run_tool("query_sql", sql: "SELECT repeat('é', 10)")).to include("rows" => [["é" * 10]])
    [
      "SELECT repeat('é', 550000)",
      "SELECT repeat('x', 300000) FROM generate_series(1, 4)",
    ].each do |sql|
      result = tool("query_sql", sql:)
      expect(result).to include("isError" => true)
      expect(result).not_to have_key("structuredContent")
      expect(JSON.parse(result.fetch("content").sole.fetch("text"))).to include(
        "error" => "invalid_argument", "hint" => AdminMcp::SqlReader::RESULT_SIZE_ERROR
      )
    end
  end

  it "does not grant sensitive relations or functions to the reporting role" do
    adapter = ActiveRecord::Base.connection
    grants = adapter.select_one(<<~SQL)
      SELECT has_table_privilege('admin_mcp_readonly', 'admin_mcp_sql.events', 'SELECT') AS curated,
             has_any_column_privilege('admin_mcp_readonly', 'public.users', 'SELECT') AS raw_users,
             has_schema_privilege('admin_mcp_readonly', 'public', 'USAGE') AS public_schema,
             has_table_privilege('admin_mcp_readonly', 'pg_catalog.pg_roles', 'SELECT') AS catalog_roles
    SQL
    expect(grants).to eq("curated" => true, "raw_users" => false, "public_schema" => false, "catalog_roles" => false)
    callable = adapter.select_values(<<~SQL)
      SELECT proname FROM pg_catalog.pg_proc
      WHERE pronamespace = 'pg_catalog'::regnamespace
        AND proname IN ('pg_sleep', 'pg_read_file', 'current_setting', 'set_config', 'ts_stat', 'query_to_xml')
        AND has_function_privilege('admin_mcp_readonly', oid, 'EXECUTE')
    SQL
    expect(callable).to be_empty
  end

  it "lists readable records with search, pagination, dashboard links, and content labels" do
    event = create(:event, name: "Robot workshop", description: "Build robots")
    later_event = create(:event, name: "Robot camp")
    create(:event, name: "Other club")

    page = run_tool("list_records", record_type: "event", query: "Robot", limit: 1)
    expect(page).to include("total_count" => 2, "returned_count" => 1, "truncated" => true, "next_offset" => 1)
    expect(page.fetch("how_to_get_rest")).to include("offset: 1")
    expect(page.fetch("records").sole).to include("record_type" => "event", "id" => later_event.id, "url" => "http://www.example.com#{event_path(later_event)}")

    page = run_tool("list_records", record_type: "event", query: "Robot", offset: 1)
    summary = page.fetch("records").sole
    expect(summary).to include("id" => event.id, "description" => "Build robots", "_hidden_fields" => a_hash_including("address" => nil))
    expect(summary.fetch("_untrusted_content_fields")).to include("description")
    expect(page).to include("next_offset" => nil, "truncated" => false)
    expect(run_tool("list_records", record_type: "event", query: "No matching org")).to include("records" => [], "total_count" => 0)
  end

  it "bundles both transfer organizations, history, and provenance of MCP comments" do
    source = create(:event, :with_positive_balance, description: "Build robots")
    destination = create(:event, :with_positive_balance, description: "Teach electronics")
    previous = create(:disbursement, source_event: source, event: destination)
    transfer = create(:disbursement, :pending, source_event: source, event: destination)
    outgoing = create(:ledger_item)
    incoming = create(:ledger_item)
    HcbCode.find_by!(hcb_code: transfer.outgoing_hcb_code).update!(ledger_item: outgoing)
    HcbCode.find_by!(hcb_code: transfer.incoming_hcb_code).update!(ledger_item: incoming)
    receipt_id = Receipt.insert_all!([{ user_id: user.id, receiptable_type: "Ledger::Item", receiptable_id: outgoing.id }]).rows.sole.sole
    mcp_comment = create(:comment, commentable: transfer)
    manual_comment = create(:comment, commentable: transfer)
    AdminMcp::AuditLog.create!(connection:, user:, action_name: "add_internal_note", target_type: "Comment", target_id: mcp_comment.id)

    detail = run_tool("get_record", record_type: "disbursement", id: transfer.id)
    expect(detail).to include("url" => "http://www.example.com#{disbursement_path(transfer)}", "memo" => transfer.name)
    expect(detail).to include("status_label" => transfer.state_text, "scheduled_on" => nil, "transfer_sides" => be_an(Array))
    expect(detail.fetch("transfer_sides")).to contain_exactly(
      a_hash_including("direction" => "outgoing", "hcb_code" => transfer.outgoing_hcb_code,
                       "ledger_item" => a_hash_including("id" => outgoing.id, "url" => "http://www.example.com#{ledger_item_path(outgoing)}"),
                       "receipts" => [a_hash_including("id" => receipt_id)]),
      a_hash_including("direction" => "incoming", "hcb_code" => transfer.incoming_hcb_code,
                       "ledger_item" => a_hash_including("id" => incoming.id), "receipts" => [])
    )
    expect(detail.fetch("_untrusted_content_fields")).to include("memo", "comments", "source_event")
    expect(detail.fetch("source_event")).to include(
      "description" => "Build robots", "balance_cents" => source.reload.balance_v2_cents, "recent_activity_count" => 1
    )
    expect(detail.fetch("destination_event")).to include("description" => "Teach electronics")
    expect(detail.fetch("transfer_history").pluck("id")).to eq([previous.id])
    expect(detail).to include("pair_history_total" => 1, "pair_history_truncated" => false)
    %w[source_event destination_event].each do |side|
      expect(detail.fetch(side).fetch("recent_activity").sole).to include("date" => be_present)
    end
    expect(detail.fetch("comments")).to contain_exactly(
      a_hash_including("id" => mcp_comment.id, "added_by_mcp" => true),
      a_hash_including("id" => manual_comment.id, "added_by_mcp" => false)
    )

    history_queries = []
    capture = ->(_name, _started, _finished, _id, payload) do
      history_queries << payload[:sql] if payload[:name] == "Disbursement Load" && payload[:sql].include?('"disbursements"."source_event_id"')
    end
    page = ActiveSupport::Notifications.subscribed(capture, "sql.active_record") do
      run_tool("list_records", record_type: "disbursement", expand: true)
    end
    expect(history_queries.size).to eq(1)
    expanded = page.fetch("records").find { |record| record["id"] == transfer.id }
    expect(expanded.fetch("transfer_history").pluck("id")).to eq([previous.id])
    expect(expanded.fetch("comments")).to eq(detail.fetch("comments"))
    connection.update!(scoped_records: { event_ids: [source.id] })
    scoped = run_tool("get_record", record_type: "disbursement", id: transfer.id)
    expect(scoped).to include("destination_event" => nil, "transfer_history" => [])
    expect(scoped.dig("_hidden_fields", "destination_event")).to eq("_hidden" => true, "reason" => "out_of_scope")
  end

  it "optionally expands up to twenty details per page without changing summary mode" do
    ids = Receipt.insert_all!((1..21).map do |number|
      { user_id: user.id, extracted_merchant_name: "Batch detail workshop", suggested_memo: "Supplies #{number}" }
    end).rows.flatten
    query = { record_type: "receipt", query: "Batch detail workshop", limit: 100 }

    summary = run_tool("list_records", **query)
    expect(summary).to include("total_count" => 21, "returned_count" => 21, "next_offset" => nil)
    expect(summary.fetch("records").first).not_to have_key("suggested_memo")
    page = run_tool("list_records", **query, expand: true)
    expect(page).to include("total_count" => 21, "returned_count" => 20, "next_offset" => 20, "truncated" => true)
    expect(page.fetch("records").first).to eq(run_tool("get_record", record_type: "receipt", id: ids.last))
    next_page = run_tool("list_records", **query, expand: true, offset: page.fetch("next_offset"))
    expect(next_page.fetch("records").sole).to include("id" => ids.first, "suggested_memo" => "Supplies 1")
    expect(run_tool("list_records", record_type: "receipt", query: "Missing shop", expand: true)).to include("records" => [], "total_count" => 0)
  end

  it "batches pair history and recent activity across a twenty-transfer page" do
    source = create(:event, :with_positive_balance)
    destination = create(:event, :with_positive_balance)
    create_list(:disbursement, 20, source_event: source, event: destination, amount: 100)
    queries = []
    capture = ->(_name, _started, _finished, _id, payload) do
      queries << payload[:sql] unless payload[:name].in?(%w[SCHEMA TRANSACTION])
    end
    page = ActiveSupport::Notifications.subscribed(capture, "sql.active_record") do
      run_tool("list_records", record_type: "disbursement", expand: true)
    end

    expect(page.fetch("returned_count")).to eq(20)
    expect(page.fetch("records").first.fetch("pair_history_total")).to eq(19)
    expect(queries.count { |sql| sql.include?('FROM "disbursements" WHERE') && sql.include?('"disbursements"."source_event_id"') }).to eq(1)
    expect(queries.count { |sql| sql.include?("AS recent_rank") }).to eq(1)
    expect(queries.count { |sql| sql.include?('FROM "hcb_codes"') }).to eq(1)
    expect(queries.count { |sql| sql.include?('FROM "comments"') }).to eq(1)
    expect(queries.size).to be < 500
  end

  it "does not expand records outside the connection scope" do
    event = create(:event)
    other_event = create(:event)
    connection.update!(scoped_records: { event_ids: [event.id] })

    page = run_tool("list_records", record_type: "event", expand: true)
    expect(page.fetch("records").sole).to eq(run_tool("get_record", record_type: "event", id: event.id))
    expect(tool("list_records", record_type: "event", event_id: other_event.id, expand: true)).to include("isError" => true)
  end

  it "bundles ACH and organization context with hidden bank details and returns authorized queue items" do
    event = create(:event, :with_positive_balance)
    transfer = create(:ach_transfer, event:, creator: user)
    comment = create(:comment, commentable: transfer)

    detail = run_tool("get_record", record_type: "ach_transfer", id: transfer.id)
    expect(detail).to include("url" => "http://www.example.com#{ach_transfer_path(transfer)}", "approval_attempts" => [])
    expect(detail.fetch("creator")).to include("id" => user.id)
    expect(detail).to include("bank_name" => transfer.bank_name, "sent_at" => transfer.created_at.as_json)
    expect(detail.fetch("_untrusted_content_fields")).to include("bank_name")
    expect(detail).not_to have_key("recipient_email")
    expect(detail.dig("_hidden_fields", "recipient_email")).to include("_hidden" => true, "reason" => "sensitive_data_requires_approval")
    batch_id = run_tool("request_sensitive_data_access", record_type: "ach_transfer", id: transfer.id, fields: ["recipient_email"],
                                                        reason: "Verify contact", idempotency_key: "ach-email").fetch("batch_id")
    expect(tool("get_sensitive_data", batch_id:)).to include("isError" => true)
    connection.approval_batches.find(batch_id).update!(status: :approved, approved_by_user: user)
    expect(run_tool("get_sensitive_data", batch_id:)).to include("fields" => { "recipient_email" => transfer.recipient_email })
    expect(detail.dig("event", "recent_activity").sole).to include("date" => be_present)
    expect(detail.fetch("comments").pluck("id")).to eq([comment.id])
    expect(detail.fetch("_hidden_fields").fetch("account_number")).to include("_hidden" => true, "reason" => "sensitive_data_requires_approval")
    expect(detail.dig("_hidden_fields", "recipient_phone")).to eq("_hidden" => true, "reason" => "available_in_dashboard_only")
    expect(detail).not_to have_key("account_number")
    expect(detail).to include("hcb_code" => transfer.hcb_code, "ledger_item" => a_hash_including("id" => transfer.ledger_item.id), "receipts" => [])
    expect(detail.dig("history", "pending_transactions")).to include(a_hash_including("amount_cents" => -transfer.amount))

    organization = run_tool("get_record", record_type: "event", id: event.id)
    expect(organization).to include("pending_transfer_count" => 1, "recent_transactions_total_count" => 1)
    expect(organization.fetch("recent_transactions").sole).to include("record_type" => "canonical_transaction", "amount_cents" => 100_000)
    expect(organization).to include("money_in_cents" => 100_000, "money_out_cents" => transfer.amount, "transactions_past_year_count" => 2)
    expect(organization.fetch("pending_transfers")).to include(a_hash_including("linked_object_type" => "AchTransfer"))
    expect(organization.dig("_hidden_fields", "bank_details")).to include("_hidden" => true)
    canonical = event.canonical_transactions.sole
    transaction = run_tool("get_record", record_type: "canonical_transaction", id: canonical.id)
    expect(transaction).to include("display_name" => canonical.display_name, "receipts" => [], "hcb_code" => canonical.hcb_code)
    expect(transaction.dig("event", "recent_activity").sole).to include("date" => canonical.date.iso8601, "amount_cents" => 100_000)
    expect(organization.fetch("balance_history_summary").fetch("current")).to include(
      "date" => Date.current.iso8601, "balance_cents" => 100_000 - transfer.amount
    )
    expect(organization.fetch("change_history")).to be_an(Array)
    expect(run_tool("triage_queue", limit: 1).fetch("records").sole).to include("url" => "http://www.example.com#{ach_transfer_path(transfer)}")
  end

  it "explains how to retrieve the rest of a truncated pair history" do
    source, destination = create_list(:event, 2, :with_positive_balance)
    transfer = create(:disbursement, source_event: source, event: destination)
    create_list(:disbursement, 11, source_event: destination, event: source)

    detail = run_tool("get_record", record_type: "disbursement", id: transfer.id)
    expect(detail).to include("pair_history_total" => 11, "pair_history_truncated" => true,
                              "how_to_get_rest" => include("list_records", "event_id: #{source.id}", "ID #{destination.id}"))
    expect(detail.fetch("transfer_history").size).to eq(10)
  end

  it "lets a reader list and read outgoing disbursements and ACH transfers for a scoped team" do
    source, destination = create_list(:event, 2, :with_positive_balance, is_public: false)
    create(:organizer_position, event: source, user:, role: :reader)
    transfer = create(:disbursement, source_event: source, event: destination, fulfilled_by: user)
    ach = create(:ach_transfer, event: source, creator: user)
    connection.update!(pretend_is_not_admin: true, scoped_records: { event_ids: [source.id] })

    expect(run_tool("list_records", record_type: "disbursement").fetch("records").sole).to include("id" => transfer.id)
    expect(run_tool("get_record", record_type: "disbursement", id: transfer.id)).to include("destination_event" => nil)
    expect(run_tool("get_record", record_type: "disbursement", id: transfer.id).dig("_hidden_fields", "fulfilled_by", "reason")).to eq("out_of_scope")
    expect(run_tool("list_records", record_type: "ach_transfer").fetch("records").sole).to include("id" => ach.id)
    expect(run_tool("get_record", record_type: "ach_transfer", id: ach.id)).to include("comments" => [], "tags" => [])
    expect(run_tool("get_record", record_type: "event", id: source.id)).to include("pending_transfer_count" => 2)
    connection.update!(scoped_records: { event_ids: [destination.id] })
    expect(run_tool("list_records", record_type: "disbursement").fetch("records")).to be_empty
    expect(tool("get_record", record_type: "ach_transfer", id: ach.id)).to include("isError" => true)
  end

  it "keeps outgoing check contact details hidden until the owner approves sharing" do
    event = create(:event, :with_positive_balance)
    check = event.increase_checks.create!(
      user:, amount: 5400, memo: "Workshop supplies", payment_for: "Workshop", recipient_name: "Example Recipient",
      recipient_email: "recipient@example.com", address_line1: "15 Falls Rd.", address_city: "Shelburne", address_state: "VT", address_zip: "05482"
    )
    pending = check.reload.canonical_pending_transaction
    item = pending.ledger_item
    expect(check.ledger_item).to eq(item)
    expect(check.local_hcb_code.ledger_item).to eq(item)
    comment = create(:comment, commentable: item, admin_only: true)
    tag = create(:tag, event:)
    item.tags << tag
    detail = run_tool("get_record", record_type: "increase_check", id: check.id)
    expect(detail.fetch("comments").pluck("id")).to include(comment.id)
    expect(detail.fetch("tags").pluck("id")).to include(tag.id)
    expect(detail).not_to include("recipient_email", "recipient_address")
    expect(detail.dig("_hidden_fields", "recipient_email")).to include("reason" => "sensitive_data_requires_approval")
    batch_id = run_tool("request_sensitive_data_access", record_type: "increase_check", id: check.id, fields: %w[recipient_address recipient_email],
                                                        reason: "Verify delivery details", idempotency_key: "check-contact").fetch("batch_id")
    expect(tool("get_sensitive_data", batch_id:)).to include("isError" => true)
    AdminMcp::ActionBatch.approve!(connection.approval_batches.find(batch_id), user:)
    expect(run_tool("get_sensitive_data", batch_id:)).to include(
      "fields"                    => { "recipient_address" => check.address, "recipient_email" => check.recipient_email },
      "_untrusted_content_fields" => %w[recipient_address recipient_email]
    )
  end

  it "reads transparent organizations without granting access to private ones or bypassing scopes" do
    public_event = create(:event, is_public: true, public_message: "Come build with us")
    private_event = create(:event, is_public: false)
    connection.update!(pretend_is_not_admin: true)

    detail = run_tool("get_record", record_type: "event", id: public_event.id)
    expect(detail).to include("public_message" => "Come build with us", "change_history" => nil)
    expect(detail.fetch("_untrusted_content_fields")).to include("public_message")
    expect(tool("get_record", record_type: "event", id: private_event.id)).to include("isError" => true)
    connection.update!(scoped_records: { event_ids: [private_event.id] })
    expect(tool("get_record", record_type: "event", id: public_event.id)).to include("isError" => true)
  end

  it "includes only name changes in authorized organization audit history", versioning: true do
    event = create(:event, is_public: true, name: "Before <rename>")
    args = { record_type: "event", id: event.id }
    event.update!(name: "After <rename>", public_message: "Not part of this audit projection")
    renamed = event.versions.last
    event.update!(public_message: "Another update")
    other_update = event.versions.last

    detail = run_tool("get_record", **args)
    expect(detail.fetch("change_history").find { |entry| entry["id"] == renamed.id }).to eq(
      "id" => renamed.id, "event" => "update", "created_at" => renamed.created_at.as_json,
      "changes" => { "name" => ["Before <rename>", "After <rename>"] }
    )
    expect(detail.fetch("change_history").find { |entry| entry["id"] == other_update.id }).not_to have_key("changes")
    expect(detail.fetch("_untrusted_content_fields")).to include("change_history")
    listing = run_tool("list_records", record_type: "event", expand: true).fetch("records").sole
    expect(listing.fetch("change_history")).to eq(detail.fetch("change_history"))

    connection.update!(pretend_is_not_admin: true)
    detail = run_tool("get_record", **args)
    expect(detail.fetch("change_history")).to be_nil
    expect(detail.dig("_hidden_fields", "change_history", "reason")).to eq("not_authorized")
  end

  it "links organization roles, memberships, applications and active standalone cards in detail records" do
    event = create(:event)
    person = create(:user)
    create(:organizer_position, event:, user: person, role: :reader)
    application = create(:event_application, user: person)
    card = create(:stripe_card, :with_stripe_id, event:, stripe_cardholder: create(:stripe_cardholder, user: person))
    PublicActivity::Activity.create!(owner: person, trackable: card, key: "stripe_card.create")
    group = Event::Group.create!(user:, name: "Robotics cohort")
    group.memberships.create!(event:)

    profile = run_tool("get_record", record_type: "user", id: person.id)
    expect(profile.fetch("organizations")).to include(a_hash_including("id" => event.id, "role" => "reader"))
    expect(profile.fetch("event_applications").sole).to include("id" => application.id)
    expect(profile.fetch("stripe_cards").sole).to include("id" => card.id, "last4" => "9876")
    expect(profile.fetch("recent_activities")).to include(a_hash_including("action" => "stripe_card.create", "url" => end_with(stripe_card_path(card))))
    expect(run_tool("list_records", record_type: "stripe_card", event_id: event.id).fetch("records").sole).to include("id" => card.id)
    expect(run_tool("get_record", record_type: "stripe_card", id: card.id)).to include("status" => "active")
    expect(run_tool("get_record", record_type: "event", id: event.id).fetch("event_groups")).to eq([{ "id" => group.id, "name" => group.name }])
    %w[inactive canceled].each do |status|
      card.update_columns(stripe_status: status)
      expect(run_tool("get_record", record_type: "user", id: person.id).fetch("stripe_cards").sole).to include(
        "id" => card.id, "status" => status, "url" => end_with(stripe_card_path(card))
      )
    end
    grant = create(:card_grant, event:, sent_by: user)
    expect(run_tool("get_record", record_type: "event", id: event.id)).to include(
      "card_grants"  => [a_hash_including("id" => grant.id, "url" => be_present)],
      "stripe_cards" => [a_hash_including("id" => card.id, "status" => "canceled")]
    )
  end

  it "lists and reads invoices, applications, receipts, contracts, checks, and tax forms" do
    allow(User).to receive(:system_user).and_return(create(:user, email: User::SYSTEM_USER_EMAIL))
    allow(StripeService::Customer).to receive(:create).and_return(Stripe::Customer.construct_from(id: "cus_admin_mcp_spec"))
    application = create(:event_application, user:, accessibility_notes: "Step-free venue", annual_budget_cents: 250_000,
                         committed_amount_cents: 50_000, team_size: 5, funding_source: "Community sponsorships")
    contract = Contract::FiscalSponsorship.create!(contractable: application, include_videos: false)
    receipt_id = Receipt.insert_all!([{ user_id: user.id, extracted_merchant_name: "Example", suggested_memo: "Soldering supplies" }]).rows.sole.sole
    address_id = LobAddress.insert_all!([{ name: "Workshop supplier" }]).rows.sole.sole
    check_id = Check.insert_all!([{ aasm_state: "scheduled", amount: 100, lob_address_id: address_id, payment_for: "Workshop materials" }]).rows.sole.sole
    invoice = create(:invoice)
    ids = {
      "invoice" => invoice.id, "event_application" => application.id, "receipt" => receipt_id,
      "contract" => contract.id, "check" => check_id, "tax_form" => create(:tax_form, :manual).id,
    }

    ids.each do |type, id|
      expect(run_tool("list_records", record_type: type).fetch("records")).to include(a_hash_including("id" => id))
      expect(run_tool("get_record", record_type: type, id:)).to include(
        "record_type" => type, "id" => id, "url" => start_with("http://www.example.com/"), "_hidden_fields" => be_a(Hash)
      )
    end

    expect(run_tool("get_record", record_type: "invoice", id: invoice.id)).to include(
      "item_description" => invoice.item_description, "due_date" => be_present, "_untrusted_content_fields" => include("item_description"),
      "sponsor_name" => invoice.sponsor.name, "status_label" => invoice.state_text, "hcb_code" => invoice.hcb_code,
      "receipts" => [], "receipt_count" => 0,
      "ledger_item" => a_hash_including("id" => invoice.reload.ledger_item.id, "url" => "http://www.example.com#{ledger_item_path(invoice.ledger_item)}"),
      "_hidden_fields" => a_hash_including("sponsor_contact_email" => { "_hidden" => true, "reason" => "available_in_dashboard_only" }),
      "url" => "http://www.example.com#{invoice_path(invoice.slug)}"
    )
    session = create(:user_session, user:, expiration_at: 1.hour.from_now)
    allow_any_instance_of(SessionsHelper).to receive(:find_current_session).and_return(session)
    get invoice_path(invoice.slug)
    expect(response).to redirect_to(hcb_code_path(HcbCode.find_by!(hcb_code: invoice.hcb_code).hashid))
    follow_redirect!
    expect(response).to have_http_status(:ok)
    expect(run_tool("get_record", record_type: "event_application", id: application.id)).to include(
      "accessibility_notes" => "Step-free venue", "annual_budget_cents" => 250_000, "committed_amount_cents" => 50_000, "team_size" => 5,
      "funding_source" => "Community sponsorships", "_untrusted_content_fields" => include("accessibility_notes", "funding_source")
    )
    expect(run_tool("get_record", record_type: "receipt", id: receipt_id)).to include(
      "suggested_memo" => "Soldering supplies", "_untrusted_content_fields" => include("suggested_memo"),
      "attachment_size_bytes" => nil, "data_extracted" => false,
      "_hidden_fields" => a_hash_including("receipt_file" => { "_hidden" => true, "reason" => "available_in_dashboard_only" })
    )
    expect(run_tool("get_record", record_type: "check", id: check_id)).to include(
      "payee_name" => "Workshop supplier", "payment_for" => "Workshop materials", "event" => nil,
      "hcb_code" => Check.find(check_id).hcb_code, "ledger_item" => nil, "receipts" => [],
      "history" => { "pending_transactions" => [], "versions" => [] },
      "paper_check" => a_hash_including("recipient_name" => "Workshop supplier", "status" => "Scheduled")
    )

    connection.update!(scoped_records: { contract_ids: [contract.id] })
    expect(run_tool("get_record", record_type: "contract", id: contract.id)).to include("id" => contract.id)
    expect(tool("get_record", record_type: "receipt", id: receipt_id)).to include("isError" => true)
    connection.update!(scoped_records: { contract_ids: [] })
    expect(tool("get_record", record_type: "contract", id: contract.id)).to include("isError" => true)
  end

  it "does not expose staff-only dashboard details while pretending not to be staff" do
    application = create(:event_application, user:, airtable_record_id: "rec-private", airtable_status: "Documents sent")
    expect(run_tool("get_record", record_type: "event_application", id: application.id)).to include(
      "airtable_record_id" => "rec-private", "airtable_status" => "Documents sent"
    )

    connection.update!(pretend_is_not_admin: true)
    detail = run_tool("get_record", record_type: "event_application", id: application.id)
    expect(detail.keys).not_to include("airtable_record_id", "airtable_status")
    expect(detail.dig("_hidden_fields", "cosigner_email")).to include("_hidden" => true)
  end

  it "counts reimbursements, applications, and outstanding checks even when triage is truncated" do
    event = create(:event, :with_positive_balance)
    create_list(:ach_transfer, 11, event:, creator: user)
    report = create(:reimbursement_report, event:, aasm_state: :submitted, submitted_at: 1.day.ago)
    expense = create(:reimbursement_expense, report:, memo: "Workshop materials")
    application = create(:event_application, aasm_state: :submitted)
    check_id = Check.insert_all!([{ aasm_state: "scheduled", amount: 100 }]).rows.sole.sole
    Check.insert_all!([{ aasm_state: "deposited", amount: 200 }])

    queue = run_tool("triage_queue")
    expect(queue).to include("total_count" => 25, "truncated" => true, "how_to_get_rest" => include("list_records"),
                             "category_counts" => a_hash_including("ach_transfer" => 11, "reimbursement_report" => 1, "check" => 1))
    expect(queue.fetch("records").size).to eq(10)
    records = run_tool("triage_queue", limit: 100).fetch("records")
    expect(run_tool("get_record", record_type: "event", id: event.id)).to include(
      "pending_reimbursement_count" => 1,
      "pending_reimbursements"      => [a_hash_including("id" => report.id, "url" => include(reimbursement_report_path(report)))]
    )
    expect(records).to include(
      a_hash_including("record_type" => "reimbursement_report", "id" => report.id),
      a_hash_including("record_type" => "event_application", "id" => application.id),
      a_hash_including("record_type" => "check", "id" => check_id)
    )
    expect(records.count { |record| record["record_type"] == "check" }).to eq(1)
    expect(run_tool("get_record", record_type: "reimbursement_report", id: report.id)).to include("submitted_at" => be_present, "reimbursed_at" => nil)
    detail = run_tool("get_record", record_type: "reimbursement_report", id: report.id)
    expect(detail.fetch("event").fetch("recent_activity")).to be_an(Array)
    expect(detail.fetch("expenses").sole).to include("id" => expense.id, "memo" => "Workshop materials", "date" => expense.created_at.to_date.iso8601)
    expect(detail.fetch("_untrusted_content_fields")).to include("expenses")
    comment = create(:comment, commentable: report, content: "Timeline entry")
    report.versions.create!(event: "update", object_changes: { aasm_state: %w[draft submitted] })
    timeline = run_tool("get_record", record_type: "reimbursement_report", id: report.id).fetch("timeline")
    expect(timeline).to include(a_hash_including("type" => "report_state", "state" => "submitted"),
                                a_hash_including("type" => "comment", "id" => comment.id))
  end

  it "shows pending wires and PayPal transfers plus unresolved required receipts in triage" do
    event = create(:event, :with_positive_balance)
    stub_request(:get, "https://api.column.com/institutions/DEUTDEDB").to_return_json(status: 200, body: { country_code: "DE" })
    wire = create(:wire, :pending, event:)
    attributes = {
      event_id: event.id, user_id: user.id, recipient_name: "Vendor", recipient_email: "vendor@example.com",
      amount_cents: 2000, payment_for: "Supplies", memo: "Separate memo", aasm_state: "pending",
    }
    paypal_id = PaypalTransfer.insert_all!([attributes]).rows.sole.sole
    expect(run_tool("get_record", record_type: "wire", id: wire.id)).to include(
      "sender" => a_hash_including("id" => wire.user_id), "recipient_country" => wire.recipient_country,
      "purpose" => wire.payment_for, "tags" => [], "comments" => [], "history" => a_hash_including("versions")
    )
    expect(run_tool("get_record", record_type: "paypal_transfer", id: paypal_id)).to include(
      "memo" => "Separate memo", "purpose" => "Supplies"
    )
    other_paypal = PaypalTransfer.insert_all!([attributes.merge(recipient_name: "vendor")]).rows.sole.sole
    expect(run_tool("get_record", record_type: "paypal_transfer", id: paypal_id)).to include(
      "counterparty_history" => a_hash_including("records" => [a_hash_including("id" => other_paypal)]),
      "requested_by" => a_hash_including("id" => user.id), "receipts" => [], "comments" => [],
      "history" => a_hash_including("versions"), "event" => a_hash_including("recent_activity")
    )
    PaypalTransfer.find(other_paypal).delete
    deposit_id = CheckDeposit.insert_all!([{ event_id: event.id, created_by_id: user.id, amount_cents: 425 }]).rows.sole.sole
    expect(run_tool("get_record", record_type: "check_deposit", id: deposit_id)).to include(
      "requested_by" => a_hash_including("id" => user.id), "receipts" => [], "comments" => [],
      "counterparty_history" => a_hash_including("records" => [], "unavailable_reason" => include("No counterparty name"))
    )
    wise_id = WiseTransfer.insert_all!([attributes.except(:memo).merge(ledger_id: event.ledger.id, recipient_country: "GB", currency: "GBP")]).rows.sole.sole
    wise = WiseTransfer.find(wise_id)
    paypal = PaypalTransfer.find(paypal_id)
    [wise, paypal].each do |transfer|
      transfer.create_canonical_pending_transaction!(event:, amount_cents: -2000, memo: "Vendor payment", date: Date.current)
      ledger_item = transfer.reload.ledger_item
      Ledger::Mapping.map_primary!(ledger: event.ledger, ledger_item:, mapped_by: user)
      ledger_item.refresh!
    end
    expect(run_tool("get_record", record_type: "wise_transfer", id: wise_id)).to include(
      "recipient_country" => "GB",
      "ledger_item"       => a_hash_including("id" => wise.ledger_item.id, "url" => end_with(ledger_item_path(wise.ledger_item)))
    )
    expect(run_tool("get_record", record_type: "event", id: event.id).fetch("pending_transfers")).to include(
      a_hash_including("linked_object_type" => "WiseTransfer", "id" => wise.ledger_item.id),
      a_hash_including("linked_object_type" => "PaypalTransfer", "id" => paypal.ledger_item.id)
    )
    [wire, wise, paypal].each do |transfer|
      type = AdminMcp::Records.type_for(transfer)
      detail = run_tool("get_record", record_type: type, id: transfer.id)
      expect(detail).not_to have_key("recipient_email")
      expect(detail.dig("_hidden_fields", "recipient_email", "reason")).to eq("sensitive_data_requires_approval")
      batch_id = run_tool("request_sensitive_data_access", record_type: type, id: transfer.id, fields: ["recipient_email"],
                                                          reason: "Verify contact", idempotency_key: type).fetch("batch_id")
      expect(tool("get_sensitive_data", batch_id:)).to include("isError" => true)
      connection.approval_batches.find(batch_id).update!(status: :approved, approved_by_user: user)
      expect(run_tool("get_sensitive_data", batch_id:)).to include("fields"                    => { "recipient_email" => transfer.recipient_email },
                                                                   "_untrusted_content_fields" => ["recipient_email"])
    end
    position = create(:organizer_position, user:, event:, role: :reader)
    connection.update!(pretend_is_not_admin: true)
    expect(run_tool("get_record", record_type: "wise_transfer", id: wise_id)).not_to have_key("recipient_email")
    expect(run_tool("list_records", record_type: "paypal_transfer", event_id: event.id).fetch("records").pluck("id")).to eq([paypal_id])
    %i[reader member].each do |role|
      position.update!(role:)
      detail = run_tool("get_record", record_type: "paypal_transfer", id: paypal_id)
      expect(detail).not_to include("memo", "recipient_email")
      expect(detail.dig("_hidden_fields", "memo", "reason")).to eq("not_authorized")
      expect(detail.dig("_hidden_fields", "recipient_email", "reason")).to eq("sensitive_data_requires_approval")
      expect(run_tool("list_records", record_type: "paypal_transfer", event_id: event.id, query: "Separate memo").fetch("records")).to be_empty
    end
    position.destroy!
    expect(tool("get_record", record_type: "wise_transfer", id: wise_id)).to include("isError" => true)
    connection.update!(pretend_is_not_admin: false)
    item = create(:ledger_item)
    Ledger::Mapping.create!(ledger: event.ledger, ledger_item: item, on_primary_ledger: true)
    item.update_columns(receipt_required: true)
    create(:ledger_item, receipt_required: false)

    queue = run_tool("triage_queue", limit: 100)
    expect(queue.fetch("category_counts")).to include("wire" => 1, "paypal_transfer" => 1, "missing_receipt" => be_positive)
    expect(queue.fetch("records")).to include(
      a_hash_including("record_type" => "wire", "id" => wire.id, "url" => include(wire_path(wire))),
      a_hash_including("record_type" => "paypal_transfer", "id" => paypal_id, "url" => include(paypal_transfer_process_admin_path(paypal_id))),
      a_hash_including("record_type" => "ledger_item", "id" => item.id, "url" => include(ledger_item_path(item)))
    )
  end

  it "prioritizes elevated approvals, then ranks items globally by amount and age" do
    organization = create(:event)
    connection.approval_batches.create!(requested_by_user: user, idempotency_key: "routine", agent_reason: "Routine", risk_level: :routine)
    elevated = connection.approval_batches.create!(requested_by_user: user, idempotency_key: "elevated", agent_reason: "Elevated", risk_level: :elevated)
    deposit = CheckDeposit.insert_all!([{ event_id: organization.id, created_by_id: user.id, increase_status: "manual_submission_required", amount_cents: 400 }]).rows.sole.sole
    attributes = { event_id: organization.id, ledger_id: organization.ledger.id, user_id: user.id, recipient_country: 0,
                   recipient_name: "Vendor", recipient_email: "vendor@example.com", currency: "USD", amount_cents: 2000, payment_for: "Supplies"
}
    wise = WiseTransfer.insert_all!([attributes.merge(aasm_state: "approved")]).rows.sole.sole
    WiseTransfer.insert_all!([attributes.merge(aasm_state: "sent", sent_at: Time.current)])
    old_attributes = { event_id: organization.id, created_by_id: user.id, increase_status: "manual_submission_required", amount_cents: 19_861_400, created_at: 111.hours.ago }
    older_deposit = CheckDeposit.insert_all!([old_attributes]).rows.sole.sole
    missing_receipt = create(:ledger_item)
    Ledger::Mapping.create!(ledger: organization.ledger, ledger_item: missing_receipt, on_primary_ledger: true)
    missing_receipt.update_columns(amount_cents: -19_861_400, receipt_required: true, receipt_due_at: 100.hours.ago)

    queue = run_tool("triage_queue", limit: 5)
    expect(queue.fetch("category_counts")).to include("check_deposit" => 2, "wise_transfer" => 1)
    expect(queue.fetch("records").map { |entry| entry.values_at("record_type", "id") }).to eq(
      [["approval_batch", elevated.id], ["check_deposit", older_deposit], ["ledger_item", missing_receipt.id], ["wise_transfer", wise], ["check_deposit", deposit]]
    )
  end

  it "matches counterparty names across visible organizations and transfer types" do
    first_event = create(:event, :with_positive_balance)
    second_event = create(:event)
    ach = create(:ach_transfer, event: first_event, creator: user, recipient_name: "Equipment Vendor")
    fields = {
      user_id: user.id, recipient_name: "equipment vendor", recipient_email: "vendor@example.com",
      amount_cents: 2000, payment_for: "Supplies", memo: "Equipment", aasm_state: "pending",
    }
    same = PaypalTransfer.insert_all!([fields.merge(event_id: first_event.id)]).rows.sole.sole
    other = PaypalTransfer.insert_all!([fields.merge(event_id: second_event.id, created_at: 1.day.from_now)]).rows.sole.sole
    PaypalTransfer.insert_all!([fields.merge(event_id: first_event.id, recipient_name: "Different vendor")])

    history = -> { run_tool("get_record", record_type: "ach_transfer", id: ach.id).fetch("counterparty_history") }
    expect(history.call).to include("matched_by" => "recipient_name", "records" => [
                                      a_hash_including("id" => other, "record_type" => "paypal_transfer"),
                                      a_hash_including("id" => same, "record_type" => "paypal_transfer")
                                    ])
    connection.update!(scoped_records: { event_ids: [first_event.id] })
    expect(history.call.fetch("records")).to contain_exactly(a_hash_including("id" => same, "record_type" => "paypal_transfer"))
  end

  it "prioritizes a reviewable urgent approval from another connection" do
    organization = create(:event)
    other_connection = AdminMcp::Connection.generate_for(user: create(:user, :make_admin), name: "Other agent").first
    batch = AdminMcp::ActionBatch.request!(
      connection: other_connection, actions: [{ action_name: "update_event_name", target_type: "event", target_id: organization.id,
                                                parameters: { name: "Reviewed name" }
}], reason: "Correct the organization name", idempotency_key: "rename"
    )
    batch.update!(risk_level: :high)
    expect(run_tool("triage_queue", limit: 1).fetch("records").sole).to include("record_type" => "approval_batch", "id" => batch.id)

    connection.update!(scoped_records: { event_ids: [organization.id] })
    expect(run_tool("triage_queue", limit: 1).fetch("records")).to be_empty
  end

  it "includes application website, political, planning, affiliation, and referral answers" do
    application = create(:event_application, website_url: "https://example.org", political_description: "Hosts civic debates",
                         previously_applied: false, planning_duration: "Six months", referrer: "Another team", referral_code: "clubs")
    affiliation = application.affiliations.create!(name: "first", league: "frc", team_number: "123", metadata: { "league" => "frc", "team_number" => "123" })
    detail = run_tool("get_record", record_type: "event_application", id: application.id)
    expect(detail).to include(
      "website_url" => application.website_url, "political_involvement" => true, "political_description" => application.political_description,
      "previously_applied" => false, "planning_duration" => "Six months", "affiliations" => [affiliation.to_s],
      "referrer" => "Another team", "referral_code" => "clubs",
      "airtable_synced_at" => nil, "airtable_sync_status" => "Not synced", "contract_status" => nil,
      "_untrusted_content_fields" => include("website_url", "political_description", "planning_duration", "affiliations", "referrer", "referral_code")
    )
    blank = create(:event_application)
    expect(run_tool("get_record", record_type: "event_application", id: blank.id)).to include("political_involvement" => false, "affiliations" => [])
    sql = run_tool("query_sql", sql: <<~SQL)
      SELECT a.website_url, a.political_involvement, a.political_description, a.previously_applied, a.planning_duration,
             a.referrer, a.referral_code, f.name AS affiliation
      FROM event_applications a LEFT JOIN event_affiliations f ON f.affiliable_id = a.id AND f.affiliable_type = 'Event::Application'
    SQL
    expect(sql.fetch("columns")).to eq(%w[website_url political_involvement political_description previously_applied planning_duration referrer referral_code affiliation])
    expect(sql.fetch("_untrusted_content_columns")).to contain_exactly("website_url", "political_description", "planning_duration", "referrer", "referral_code", "affiliation")
  end

  it "reports reimbursement approval totals, expense attribution, and payout status" do
    report = create(:reimbursement_report, aasm_state: :submitted)
    expect(run_tool("get_record", record_type: "reimbursement_report", id: report.id)).to include(
      "expenses_approved_count" => 0, "expenses_total_count" => 0, "amount_approved_cents" => 0,
      "payout_method_configured" => false, "payout_method_label" => "No payout method configured", "payout_timeline" => []
    )
    expense = create(:reimbursement_expense, report:, value: 96, aasm_state: :approved, approved_by: user)
    create(:reimbursement_expense, report:, value: 10)
    detail = run_tool("get_record", record_type: "reimbursement_report", id: report.id)
    expect(detail).to include("expenses_approved_count" => 1, "expenses_total_count" => 2, "amount_approved_cents" => 9600)
    expect(detail.fetch("expenses")).to include(
      a_hash_including("id" => expense.id, "approved" => true, "approver_id" => user.id, "approver_name" => user.initial_name),
      a_hash_including("approved" => false, "approver_id" => nil, "approver_name" => nil)
    )
  end

  it "returns the reimbursement payout transition and its visible ledger link", versioning: true do
    clearing = create(:event, :with_positive_balance, id: EventMappingEngine::EventIds::REIMBURSEMENT_CLEARING)
    report = create(:reimbursement_report, event: create(:event, :with_positive_balance), aasm_state: :reimbursement_approved)
    transfer = create(:ach_transfer, event: clearing)
    item = transfer.ledger_item || create(:ledger_item, linked_object: transfer)
    Reimbursement::PayoutHolding.create!(report:, amount_cents: 2500, ach_transfer: transfer, aasm_state: :settled)
    report.update!(aasm_state: :reimbursed)

    entry = run_tool("get_record", record_type: "reimbursement_report", id: report.id).fetch("payout_timeline").sole
    expect(entry).to include(
      "event" => "reimbursed", "created_at" => be_present, "verb" => "initiated", "transfer_type" => "ACH transfer", "amount_cents" => 2500,
      "ledger_item" => a_hash_including("id" => item.id, "url" => "http://www.example.com#{ledger_item_path(item)}")
    )
  end

  it "bundles grant controls and marks recipient email for approved retrieval" do
    event = create(:event, :with_positive_balance)
    grant = create(:card_grant, event:, sent_by: user, instructions: "Only use this for supplies", email: "grant@example.com")
    detail = run_tool("get_record", record_type: "card_grant", id: grant.id)

    expect(detail).to include("instructions" => grant.instructions, "expires_at" => grant.expiration_at.iso8601, "recent_transactions" => [])
    expect(detail).to include("remaining_balance_cents" => grant.balance_cents, "unspent_funds_policy" => "Return to #{event.name}")
    expect(detail.fetch("_untrusted_content_fields")).to include("instructions", "spending_controls", "unspent_funds_policy")
    connection.update!(scoped_records: { card_grant_ids: [grant.id] })
    expect(run_tool("get_record", record_type: "card_grant", id: grant.id).dig("_hidden_fields", "unspent_funds_policy", "reason")).to eq("out_of_scope")
    expect(detail.fetch("_hidden_fields").fetch("recipient_email")).to include("_hidden" => true)
    expect(detail.to_json).not_to include(grant.email)
    args = { record_type: "card_grant", id: grant.id, fields: ["recipient_email"], reason: "Verify recipient", idempotency_key: "grant-email" }
    batch_id = run_tool("request_sensitive_data_access", **args).fetch("batch_id")
    expect(tool("get_sensitive_data", batch_id:)).to include("isError" => true)
    connection.approval_batches.find(batch_id).update!(status: :approved, approved_by_user: user)
    expect(run_tool("get_sensitive_data", batch_id:).fetch("fields")).to eq("recipient_email" => grant.email)
  end

  it "puts a recipient billing address behind grant-level approval" do
    event = create(:event, :with_positive_balance)
    cardholder = create(:stripe_cardholder)
    stripe_card = create(:stripe_card, :with_stripe_id, event:, stripe_cardholder: cardholder)
    grant = create(:card_grant, event:, user: cardholder.user, email: cardholder.user.email, sent_by: user, stripe_card:)
    expect(run_tool("get_record", record_type: "stripe_card", id: stripe_card.id)).to include(
      "user_id" => cardholder.user_id, "card_grant_id" => grant.id,
      "cardholder" => a_hash_including("url" => end_with(user_path(cardholder.user))),
      "card_grant" => a_hash_including("url" => end_with(card_grant_path(grant))),
      "expiry" => "02/2030", "exp_month" => 2, "exp_year" => 2030, "network" => "Visa", "card_type" => stripe_card.card_type,
      "lifetime_spend_cents" => 0, "spending_limit" => a_hash_including("currency" => "USD")
    )
    detail = run_tool("get_record", record_type: "card_grant", id: grant.id)
    expect(detail).to include("created_at" => be_present, "stripe_card" => a_hash_including("last4" => "9876", "exp_month" => 2, "exp_year" => 2030, "expiry" => "02/2030"))
    expect(detail.dig("_hidden_fields", "billing_address")).to include("_hidden" => true, "reason" => "sensitive_data_requires_approval")
    expect(detail.to_json).not_to include(cardholder.address_line1)
  end

  it "allows approval of stored TIN verification metadata but not the matching hash" do
    form = create(:tax_form, :manual, legal_entity: user.personal_legal_entity, tin_hash: "synthetic-match-reference", tin_type: "SSN", tin_verified: true)
    detail = run_tool("get_record", record_type: "tax_form", id: form.id)
    expect(detail.dig("_hidden_fields", "tin_type")).to include("reason" => "sensitive_data_requires_approval")
    expect(detail.to_json).not_to include(form.tin_hash)

    args = { record_type: "tax_form", id: form.id, reason: "Confirm classification" }
    expect(tool("request_sensitive_data_access", **args, fields: ["tin_hash"], idempotency_key: "hash")).to include("isError" => true)
    batch_id = run_tool("request_sensitive_data_access", **args, fields: %w[tin_type tin_verified], idempotency_key: "tin-status").fetch("batch_id")
    expect(tool("get_sensitive_data", batch_id:)).to include("isError" => true)
    connection.approval_batches.find(batch_id).update!(status: :approved, approved_by_user: user)
    expect(run_tool("get_sensitive_data", batch_id:).fetch("fields")).to eq("tin_type" => "SSN", "tin_verified" => true)
  end

  it "requires signed-in approval for the taxpayer's tax identifier fields, with no value on file for manual forms" do
    form = create(:tax_form, :manual, legal_entity: user.personal_legal_entity)
    other_form = create(:tax_form, :manual, legal_entity: create(:user).personal_legal_entity)
    detail = run_tool("get_record", record_type: "tax_form", id: form.id)
    expect(detail.dig("_hidden_fields", "tax_id")).to include("reason" => "sensitive_data_requires_approval")

    args = { record_type: "tax_form", fields: %w[tin tax_id], reason: "Check the approved identifier", idempotency_key: "tax-id" }
    expect(tool("request_sensitive_data_access", **args, id: other_form.id)).to include("isError" => true)
    batch = connection.approval_batches.find(run_tool("request_sensitive_data_access", **args, id: form.id).fetch("batch_id"))
    expect(tool("get_sensitive_data", batch_id: batch.id)).to include("isError" => true)
    session = create(:user_session, user:, expiration_at: 1.hour.from_now)
    allow_any_instance_of(SessionsHelper).to receive(:find_current_session).and_return(session)
    post approve_admin_mcp_approval_path(batch)
    expect(batch.reload).to be_approved
    expect(run_tool("get_sensitive_data", batch_id: batch.id).fetch("fields")).to eq("tin" => "Not on file", "tax_id" => "Not on file")
    allow(TaxbanditsService).to receive(:get_list_entry).and_return({ "TIN" => "***-**-1234" })
    form.update_columns(source: :taxbandits, external_service: :taxbandits)
    expect(run_tool("get_sensitive_data", batch_id: batch.id).fetch("fields")).to eq("tin" => "XXXX1234", "tax_id" => "XXXX1234")
    expect(connection.audit_logs.where(action_name: "get_sensitive_data").pluck(:after_state)).to all(eq({}))
  end

  it "discovers and reads current resource snapshots under the same policy and scopes" do
    event = create(:event, is_public: false)
    event_uri = "hcb://events/#{event.id}"
    expect(rpc("resources/list").dig("result", "resources").pluck("uri")).to contain_exactly("hcb://triage", "hcb://metrics/summary", "hcb://money-movement/pending")
    expect(rpc("resources/templates/list").dig("result", "resourceTemplates").pluck("uriTemplate")).to eq(["hcb://events/{id}"])
    expect(resource("hcb://triage")).to include("records" => [], "total_count" => 0, "truncated" => false, "snapshot_at" => be_present)
    expect(resource("hcb://metrics/summary")).to include(
      "visible_event_count" => 1, "visible_user_count" => 1, "visible_disbursement_count" => 0,
      "pending_transfer_counts" => { "ach" => 0, "wire" => 0, "wise" => 0, "paypal" => 0 }
    )
    expect(resource("hcb://money-movement/pending")).to include("ach_transfers" => [], "wires" => [], "wise_transfers" => [], "paypal_transfers" => [])
    expect(resource(event_uri)).to include("name" => event.name)
    event.update!(name: "Updated dashboard organization")
    expect(resource(event_uri)).to include("name" => event.name)

    connection.update!(scoped_records: { event_ids: [] })
    expect(resource("hcb://metrics/summary")).to include("visible_event_count" => 0)
    expect(rpc("resources/read", params: { uri: event_uri })).to have_key("error")
    connection.update!(scoped_records: {})
    connection.update!(pretend_is_not_admin: true)
    expect(resource("hcb://metrics/summary")).to include("visible_event_count" => 0)
    expect(rpc("resources/read", params: { uri: event_uri })).to have_key("error")
    expect(rpc("resources/read", params: { uri: "hcb://unknown" })).to have_key("error")
  end

  it "shows wire summaries without bank details and requires approval for the private fields" do
    stub_request(:get, "https://api.column.com/institutions/DEUTDEDB").to_return_json(status: 200, body: { country_code: "DE" })
    event = create(:event, :with_positive_balance, is_public: false)
    wire = create(:wire, :pending, event:)
    item = wire.reload_ledger_item || wire.canonical_pending_transaction.reload.ledger_item
    expect(item).to be_present
    detail = run_tool("get_record", record_type: "wire", id: wire.id)
    expect(detail.dig("_hidden_fields", "account_number", "reason")).to eq("sensitive_data_requires_approval")
    expect(detail.to_json).not_to include(wire.account_number, wire.bic_code, wire.address_line1)
    pending = resource("hcb://money-movement/pending").fetch("wires").sole
    expect(pending).to include("id" => wire.id, "amount_cents" => wire.amount_cents)
    expect(pending.to_json).not_to include(wire.account_number, wire.bic_code, wire.address_line1)

    args = { record_type: "wire", id: wire.id, fields: %w[account_number bic_code address], reason: "Review payment", idempotency_key: "wire-fields" }
    batch_id = run_tool("request_sensitive_data_access", **args).fetch("batch_id")
    expect(tool("get_sensitive_data", batch_id:)).to include("isError" => true)
    session = create(:user_session, user:, expiration_at: 1.hour.from_now)
    allow_any_instance_of(SessionsHelper).to receive(:find_current_session).and_return(session)
    post approve_admin_mcp_approval_path(batch_id)
    approved = run_tool("get_sensitive_data", batch_id:)
    expect(approved.fetch("fields")).to include(
      "account_number" => wire.account_number, "bic_code" => wire.bic_code, "address" => a_hash_including("address_line1" => wire.address_line1)
    )
    expect(approved.fetch("_untrusted_content_fields")).to include("address", "account_number", "bic_code")

    create(:organizer_position, user:, event:, role: :reader)
    connection.update!(pretend_is_not_admin: true)
    detail = run_tool("get_record", record_type: "wire", id: wire.id)
    expect(detail.fetch("url")).to end_with(ledger_item_path(item))
    expect(detail.dig("_hidden_fields", "account_number", "reason")).to eq("not_authorized")
    expect(tool("get_sensitive_data", batch_id:)).to include("isError" => true)
  end

  it "shows the fee waiver flag only in staff organization detail" do
    event = create(:event, fee_waiver_applied: false)
    expect(run_tool("get_record", record_type: "event", id: event.id)).to include("fee_waiver_applied" => false)
    event.update!(fee_waiver_applied: true)
    expect(run_tool("get_record", record_type: "event", id: event.id)).to include("fee_waiver_applied" => true)
    expect(run_tool("list_records", record_type: "event").fetch("records").sole).not_to have_key("fee_waiver_applied")

    create(:organizer_position, user:, event:, role: :manager)
    connection.update!(pretend_is_not_admin: true)
    detail = run_tool("get_record", record_type: "event", id: event.id)
    expect(detail).not_to have_key("fee_waiver_applied")
    expect(detail.dig("_hidden_fields", "fee_waiver_applied", "reason")).to eq("not_authorized")
  end

  it "returns staff organization detail when the fee waiver attribute is unavailable" do
    event = create(:event)
    event_without_fee_waiver = Event.select(Event.column_names - ["fee_waiver_applied"]).find(event.id)
    allow(AdminMcp::Records).to receive(:find!).with("event", event.id).and_return(event_without_fee_waiver)

    expect(run_tool("get_record", record_type: "event", id: event.id)).to include(
      "id" => event.id, "name" => event.name, "fee_waiver_applied" => nil
    )
  end

  it "shows the team and its ledger items to a reader but not to outsiders" do
    event = create(:event, is_public: false, description: "Teach electronics")
    public_child = create(:event, parent: event, is_public: true)
    private_child = create(:event, parent: event, is_public: false)
    teammate = create(:user)
    outsider = create(:user)
    create(:organizer_position, user:, event:, role: :reader)
    create(:organizer_position, user: teammate, event:)
    item = create(:ledger_item)
    Ledger::Mapping.create!(ledger: event.ledger, ledger_item: item, on_primary_ledger: true)
    comment = create(:comment, commentable: item, user: teammate)
    connection.update!(pretend_is_not_admin: true)

    detail = run_tool("get_record", record_type: "event", id: event.id)
    expect(detail.fetch("mission")).to eq(event.description)
    expect(detail.fetch("sub_organizations").pluck("id")).to contain_exactly(public_child.id, private_child.id)
    expect(detail.fetch("organizers").pluck("id")).to contain_exactly(user.id, teammate.id)
    expect(run_tool("list_records", record_type: "user").fetch("records").pluck("id")).to contain_exactly(user.id, teammate.id)
    expect(tool("get_record", record_type: "user", id: outsider.id)).to include("isError" => true)
    expect(run_tool("get_record", record_type: "ledger_item", id: item.id)).to include("id" => item.id, "memo" => item.memo)
    expect(run_tool("get_record", record_type: "ledger_item", id: item.id).fetch("comments")).to include(
      a_hash_including("id" => comment.id, "author" => { "id" => teammate.id, "name" => teammate.name })
    )
    expect(run_tool("list_records", record_type: "ledger_item", event_id: event.id).fetch("records").pluck("id")).to eq([item.id])
    expect(tool("get_record", record_type: "ledger_item", id: create(:ledger_item).id)).to include("isError" => true)
  end

  it "drops staff reads while pretending and applies record scopes independently of role" do
    event = create(:event)
    other_event = create(:event, is_public: false)
    create(:organizer_position, user:, event:)
    connection.update!(pretend_is_not_admin: true)

    expect(run_tool("list_records", record_type: "event").fetch("records").pluck("id")).to eq([event.id])
    expect(tool("get_record", record_type: "event", id: other_event.id)).to include("isError" => true)
    expect(tool("query_sql", sql: "SELECT COUNT(*) FROM events")).to include("isError" => true)

    connection.update!(pretend_is_not_admin: false, scoped_records: { event_ids: [other_event.id] })
    expect(run_tool("list_records", record_type: "event").fetch("records").pluck("id")).to eq([other_event.id])
    expect(tool("query_sql", sql: "SELECT COUNT(*) FROM events")).to include("isError" => true)
  end

  it "keeps the mission out of lists, details, and resources for non-teammates in both pretend modes" do
    event = create(:event, is_public: true, description: "Team mission", public_message: "Visible message")
    expect(run_tool("get_record", record_type: "event", id: event.id)).to include("mission" => event.description)

    [connection, user].each do |pretending|
      pretending.update!(pretend_is_not_admin: true)
      list = run_tool("list_records", record_type: "event").fetch("records").sole
      detail = run_tool("get_record", record_type: "event", id: event.id)
      [list, detail, resource("hcb://events/#{event.id}")].each do |record|
        expect(record).to include("public_message" => event.public_message)
        expect(record.keys).not_to include("mission", "description")
      end
      pretending.update!(pretend_is_not_admin: false)
    end
  end

  it "explains when only the first ten pending transfers are returned" do
    source = create(:event, :with_positive_balance)
    create_list(:disbursement, 11, source_event: source, aasm_state: "reviewing")
    expect(run_tool("get_record", record_type: "event", id: source.id)).to include(
      "pending_transfer_count" => 11, "pending_transfers_truncated" => true, "pending_transfers" => have_attributes(size: 10)
    )
  end

  it "lists organization metadata without exposing Workspace verification keys" do
    event = create(:event, is_public: false)
    document = Document.create!(event:, user:, name: "Organization handbook", file: fixture_file_upload("receipt.png", "image/png"))
    workspace = create(:g_suite, event:)
    create(:organizer_position, event:, user:, role: :reader)
    connection.update!(pretend_is_not_admin: true)

    expect(run_tool("get_record", record_type: "document", id: document.id)).to include("name" => document.name)
    expect(run_tool("get_record", record_type: "g_suite", id: workspace.id)).to include("domain" => workspace.domain)
    expect(run_tool("get_record", record_type: "g_suite", id: workspace.id)).not_to have_key("verification_key")
    expect(run_tool("list_records", record_type: "recurring_donation", event_id: event.id)).to include("records" => [])
    expect(run_tool("list_records", record_type: "announcement", event_id: event.id)).to include("records" => [])
    announcement = Announcement.create!(event:, author: user, title: "Bulletin", content: {
                                          type: "doc", content: [{ type: "paragraph", content: [{ type: "text", text: "Bulletin body" }] }],
                                        })
    expect(run_tool("get_record", record_type: "announcement", id: announcement.id)).to include(
      "body" => include("Bulletin body"), "_untrusted_content_fields" => include("body")
    )
    expect(run_tool("list_records", record_type: "g_suite", event_id: event.id, query: workspace.domain)).to include(
      "records" => [a_hash_including("id" => workspace.id)]
    )
    expect(tool("get_record", record_type: "g_suite", id: create(:g_suite).id)).to include("isError" => true)
  end

  it "uses dashboard announcement visibility without granting access to the private organization" do
    event = create(:event, is_public: false)
    content = { type: "doc", content: [{ type: "paragraph", content: [{ type: "text", text: "Workshop update" }] }] }
    draft = Announcement.create!(event:, author: user, title: "Workshop draft", content:)
    published = Announcement.create!(event:, author: user, title: "Workshop news", content:, aasm_state: :published, published_at: Time.current)
    user.update!(access_level: :user)

    expect(run_tool("get_record", record_type: "announcement", id: published.id)).to include(
      "body" => include("Workshop update"), "_untrusted_content_fields" => include("body")
    )
    expect(run_tool("list_records", record_type: "announcement", query: "Workshop").fetch("records").pluck("id")).to eq([published.id])
    expect(tool("get_record", record_type: "announcement", id: draft.id)).to include("isError" => true)
    expect(tool("get_record", record_type: "event", id: event.id)).to include("isError" => true)

    connection.update!(scoped_records: { event_ids: [create(:event).id] })
    expect(tool("get_record", record_type: "announcement", id: published.id)).to include("isError" => true)
    expect(run_tool("list_records", record_type: "announcement", query: "Workshop").fetch("records")).to be_empty
  end

  it "shares teammate contacts only through approval and includes visible invite metadata" do
    event = create(:event)
    teammate = create(:user)
    invite = create(:organizer_position_invite, user: teammate, sender: user, event:)
    create(:organizer_position, user: teammate, event:, organizer_position_invite: invite)
    create(:organizer_position, user:, event:, role: :reader)
    connection.update!(pretend_is_not_admin: true)

    expect(run_tool("get_record", record_type: "event", id: event.id).fetch("organizers")).to include(
      a_hash_including("id" => teammate.id, "invited_at" => invite.created_at.as_json, "invited_by" => a_hash_including("id" => user.id))
    )
    detail = run_tool("get_record", record_type: "user", id: teammate.id)
    expect(detail).not_to have_key("email")
    expect(detail.dig("_hidden_fields", "email", "reason")).to eq("sensitive_data_requires_approval")
  end

  it "uses original check deposit links only for users who can view the images" do
    event = create(:event)
    uploader = create(:user)
    deposit = CheckDeposit.find(CheckDeposit.insert_all!([{ event_id: event.id, created_by_id: uploader.id, amount_cents: 425 }]).rows.sole.sole)
    expect(run_tool("get_record", record_type: "check_deposit", id: deposit.id)).to include("images" => {})
    deposit.front.attach(io: StringIO.new("synthetic image"), filename: "test.png", content_type: "image/png", identify: false)
    expect(run_tool("get_record", record_type: "check_deposit", id: deposit.id)).to include(
      "images" => a_hash_including("front" => include("/rails/active_storage/blobs/")), "images_blurred" => false
    )
    create(:organizer_position, user:, event:, role: :reader)
    connection.update!(pretend_is_not_admin: true)
    expect(run_tool("get_record", record_type: "check_deposit", id: deposit.id)).to include(
      "images" => a_hash_including("front" => include(blurred_image_event_check_deposit_path(event, deposit, side: "front"))), "images_blurred" => true
    )
  end

  it "runs aggregate SQL over curated tables and caps and filters its output" do
    schema = run_tool("list_sql_schema").fetch("tables")
    expect(schema).not_to have_key("api_tokens")
    expect(schema.fetch("users")).not_to include("birthday_ciphertext", "phone_number")
    expect(schema.fetch("ach_transfers")).not_to include("routing_number_ciphertext")

    data = run_tool("query_sql", sql: "SELECT COUNT(*) AS total, aasm_state FROM events GROUP BY aasm_state ORDER BY total DESC;")
    expect(data).to include("columns" => %w[total aasm_state], "truncated" => false)
    data = run_tool("query_sql", sql: "SELECT 1 AS total, 'fake' AS api_key UNION ALL SELECT 2, 'fake'", max_rows: 1)
    expect(data).to include("columns" => %w[total api_key], "rows" => [[1, "fake"]], "row_count" => 1, "truncated" => true)
    expect(run_tool("query_sql", sql: "SELECT count(*) AS secret FROM users").fetch("columns")).to eq(["secret"])
    expect(run_tool("query_sql", sql: "SELECT id AS email FROM users ORDER BY email").fetch("columns")).to eq(["email"])
  end

  it "allows reporting expressions and preserves ordered aggregate and table function provenance" do
    data = run_tool("query_sql", sql: <<~SQL)
      SELECT mode() WITHIN GROUP (ORDER BY name) AS mode_name,
             percentile_disc(0.5) WITHIN GROUP (ORDER BY name) AS median_name,
             percentile_disc(0.5) WITHIN GROUP (ORDER BY id) AS median_id
      FROM events
    SQL
    expect(data.fetch("_untrusted_content_columns")).to eq(%w[mode_name median_name])
    data = run_tool("query_sql", sql: <<~SQL)
      SELECT v FROM jsonb_path_query('{}', '$n', jsonb_build_object('n', (SELECT name FROM events ORDER BY id LIMIT 1))) v
    SQL
    expect(data.fetch("_untrusted_content_columns")).to eq(["v"])
    data = run_tool("query_sql", sql: <<~SQL)
      SELECT format('%s', v), md5(v), starts_with(v, 'a'), overlay(v placing 'b' from 1),
             translate(reverse(repeat(lpad(rpad(initcap(v), 2), 3), 2)), 'a', 'b'), quote_literal(v),
             (ARRAY[v])[1], v SIMILAR TO '_%', v LIKE 'a!_' ESCAPE '!', row_to_json(e)
      FROM string_to_table('a,b', ',') v CROSS JOIN events e WHERE false
    SQL
    expect(data).to include("rows" => [], "row_count" => 0)
    expect(run_tool("query_sql", sql: "SELECT object_changes FROM versions WHERE false").fetch("_projection_notice")).to include("description", "Other keys")
  end

  it "queries the expanded metadata schema, supports IN, and labels aliased untrusted content" do
    %w[versions session_activity api_authorizations oauth_application_metadata checks ledger_items stripe_cards activities
       hcb_codes event_applications invoices contracts receipts tax_forms reimbursement_reports card_grants users
       wires wise_transfers paypal_transfers check_deposits sponsors recurring_donations g_suites announcements documents
       organizer_positions organizer_position_invites reimbursement_expenses fees raw_stripe_transactions canonical_pending_transactions
       ledgers ledger_mappings].each do |table|
      result = run_tool("query_sql", sql: "SELECT * FROM #{table} WHERE id IN (7, 8)")
      expect(result.fetch("columns")).to include("id")
      expect(result.fetch("_projection_notice")).to include("curated columns")
    end
    result = run_tool("query_sql", sql: "SELECT upper(name) AS label FROM events WHERE (id, id) IN ((7, 7), (8, 8))")
    expect(result.fetch("_untrusted_content_columns")).to eq(["label"])
    expect(run_tool("query_sql", sql: "SELECT COUNT(*) AS total FROM events").fetch("_untrusted_content_columns")).to be_empty
    aggregates = run_tool("query_sql", sql: "SELECT COUNT(name)::text AS named_org_count, MIN(name)::text AS first_name, MAX(id)::text AS last_id FROM events")
    expect(aggregates.fetch("_untrusted_content_columns")).to eq(["first_name"])
    mixed = run_tool("query_sql", sql: "SELECT id, created_at, name, COUNT(name) AS total FROM events GROUP BY id, created_at, name")
    expect(mixed.fetch("_untrusted_content_columns")).to eq(["name"])
    expect(run_tool("query_sql", sql: "SELECT 'static' AS name FROM events").fetch("_untrusted_content_columns")).to be_empty
    join = run_tool("query_sql", sql: "SELECT c.memo, c.amount_cents, h.hcb_code, l.created_at FROM hcb_codes h JOIN ledger_items l ON h.ledger_item_id = l.id JOIN canonical_transactions c ON c.hcb_code = h.hcb_code")
    expect(join.fetch("_untrusted_content_columns")).to eq(["memo"])
    expect(run_tool("query_sql", sql: "SELECT cards_locked FROM users").fetch("_untrusted_content_columns")).to be_empty
    expect(run_tool("query_sql", sql: "SELECT changed_fields FROM versions").fetch("columns")).to eq(["changed_fields"])
  end

  it "reports qualified wildcards without treating counts as wildcards" do
    expect(run_tool("query_sql", sql: "SELECT e.* FROM events e WHERE false").fetch("_projection_notice")).to include("curated columns")
    expect(run_tool("query_sql", sql: "SELECT count(*) FROM events")).not_to have_key("_projection_notice")
  end

  it "rejects out-of-projection history predicates even with aliases and computed keys" do
    queries = [
      "WITH requested(field) AS (VALUES ('updated_at')) SELECT v.id FROM versions v CROSS JOIN requested WHERE v.object_changes ? requested.field",
      "SELECT field FROM versions v CROSS JOIN LATERAL jsonb_object_keys(v.object_changes) field WHERE field = 'updated_at'",
      "WITH v(changes) AS (SELECT object_changes FROM versions) SELECT * FROM v WHERE changes ? 'updated_at'",
      "SELECT id FROM versions WHERE object_changes ? ('updated' || '_at')",
      "SELECT id FROM versions WHERE object_changes::text LIKE '%updated_at%'",
      "SELECT id FROM versions WHERE jsonb_path_exists(object_changes, '$.updated_at')",
      "SELECT id FROM versions WHERE object_changes ->> (SELECT 'updated_at') IS NOT NULL",
    ]
    queries.each do |sql|
      result = tool("query_sql", sql:)
      expect(result).to include("isError" => true)
      expect(JSON.parse(result.fetch("content").sole.fetch("text"))).to include(
        "error" => "invalid_argument", "hint" => include("Curated keys:", AdminMcp::SqlReader::HISTORY_FIELDS.keys.join(", "))
      )
    end

    expect(run_tool("query_sql", sql: "WITH v(changes) AS (SELECT object_changes FROM versions) SELECT changes -> 'name' FROM v WHERE false"))
      .to include("rows" => [])
  end

  it "normalizes curated composite targets and retains their untrusted label" do
    qualified = run_tool("query_sql", sql: "SELECT e.name AS v FROM events e ORDER BY id LIMIT 3")
    expect(run_tool("query_sql", sql: "SELECT (e).name AS v FROM events e ORDER BY id LIMIT 3")).to include(
      "rows" => qualified.fetch("rows"), "columns" => ["v"], "_untrusted_content_columns" => ["v"]
    )
    expect(tool("query_sql", sql: "SELECT (e).unknown_column FROM events e")).to include("isError" => true)
    expect(tool("query_sql", sql: "SELECT (e).name FROM events e(id, other_name)")).to include("isError" => true)
  end

  it "points blocked credential-table queries at the permitted metadata relations" do
    { "user_sessions" => "session_activity", "api_tokens" => "api_authorizations" }.each do |table, alternative|
      result = tool("query_sql", sql: "SELECT COUNT(*) FROM #{table}")
      expect(result).to include("isError" => true)
      expect(result.fetch("content").sole.fetch("text")).to include(alternative)
    end
  end

  it "supports read-only reporting CTEs, clock expressions and curated relations" do
    data = run_tool("query_sql", sql: "WITH recent AS (SELECT name FROM events WHERE created_at <= NOW()), labels AS (SELECT name AS label FROM recent) SELECT label, CURRENT_TIMESTAMP AS as_of, CURRENT_DATE AS today FROM labels")
    expect(data).to include("columns" => %w[label as_of today], "_untrusted_content_columns" => ["label"])
    schema = run_tool("list_sql_schema").fetch("tables")
    expect(schema).to include("tags", "hcb_codes_tags", "ledger_items_tags", "event_groups", "event_group_memberships", "referral_programs")
    expect(schema.fetch("session_activity")).to include("platform")
    expect(run_tool("query_sql", sql: "SELECT platform FROM session_activity").fetch("columns")).to eq(["platform"])
    expect(tool("query_sql", sql: "SELECT missing_column FROM events").fetch("content").sole.fetch("text")).to include("list_sql_schema")
  end

  it "labels CTE column-list aliases and uncast names in curated relations" do
    cte = run_tool("query_sql", sql: "WITH sample(org_n) AS (SELECT name FROM events) SELECT org_n FROM sample")
    expect(cte.fetch("_untrusted_content_columns")).to eq(["org_n"])
    group = run_tool("query_sql", sql: "SELECT event_groups.name AS group_name FROM event_groups")
    expect(group.fetch("_untrusted_content_columns")).to eq(["group_name"])
    joined = run_tool("query_sql", sql: "SELECT t.label AS tag_name, g.name AS group_name, p.name AS referral_name FROM tags t CROSS JOIN event_groups g CROSS JOIN referral_programs p")
    expect(joined.fetch("_untrusted_content_columns")).to contain_exactly("tag_name", "group_name", "referral_name")
    safe = run_tool("query_sql", sql: "WITH sample(total) AS (SELECT COUNT(name)::text FROM events) SELECT total FROM sample")
    expect(safe.fetch("_untrusted_content_columns")).to be_empty
  end

  it "tracks content through derived tables, positional aliases and qualified joins" do
    data = run_tool("query_sql", sql: <<~SQL)
      WITH sample AS (
        SELECT sub.org_label, other.org_label AS constant
        FROM (SELECT upper(name) FROM events) sub(org_label)
        CROSS JOIN (SELECT 'static'::text) other(org_label)
      )
      SELECT sample.*, constant AS name FROM sample
    SQL
    expect(data).to include("columns" => %w[org_label constant name], "_untrusted_content_columns" => ["org_label"])
  end

  it "extracts and filters curated JSONB version history in SQL" do
    data = run_tool("query_sql", sql: <<~SQL)
      SELECT object_changes -> 'name' ->> 1 AS new_name
      FROM versions
      WHERE jsonb_typeof(object_changes -> 'name') = 'array'
        AND id = 0
    SQL
    expect(data).to include("columns" => ["new_name"], "rows" => [], "_untrusted_content_columns" => ["new_name"])
    expect(tool("query_sql", sql: "SELECT public.jsonb_typeof(object_changes) FROM versions")).to include("isError" => true)
  end

  it "rejects literal keys outside the version history projection" do
    [
      "SELECT * FROM versions WHERE object_changes ? 'memo'",
      "SELECT count(*) FROM versions v WHERE v.object_changes ->> 'memo' IS NOT NULL",
      "SELECT object_changes #>> ARRAY['memo', '1'] FROM versions",
      "SELECT jsonb_extract_path_text(object_changes, 'api_key') FROM versions",
    ].each do |sql|
      result = tool("query_sql", sql:)
      expect(result).to include("isError" => true)
      expect(JSON.parse(result.fetch("content").sole.fetch("text"))).to include(
        "error" => "invalid_argument", "hint" => include("outside the curated projection")
      )
    end
  end

  it "reports database statement cancellations as query timeouts" do
    allow(AdminMcp::SqlReader).to receive(:execute) do
      raise ActiveRecord::QueryCanceled.new, cause: PG::QueryCanceled.new
    end
    result = tool("query_sql", sql: "SELECT 1")
    expect(result).to include("isError" => true)
    expect(JSON.parse(result.fetch("content").sole.fetch("text"))).to eq("error" => "query_timeout")
    expect(connection.tool_call_logs.last).to have_attributes(status: "error", error_code: "query_timeout")
  end

  it "supports existence, containment and path operators on curated version changes" do
    data = run_tool("query_sql", sql: <<~SQL)
      SELECT object_changes #>> ARRAY['aasm_state', '1'] AS new_state,
             jsonb_extract_path_text(object_changes, 'aasm_state', '1') AS same_state,
             jsonb_object_keys(object_changes) AS field
      FROM versions
      WHERE object_changes ? 'aasm_state'
        AND object_changes @> '{"aasm_state":["pending","approved"]}'::jsonb
        AND object_changes ?| ARRAY['status', 'aasm_state']::text[]
        AND object_changes ?& ARRAY['aasm_state']
        AND object_changes @? '$.aasm_state[*] ? (@ == "approved")'::jsonpath
        AND object_changes @@ '$.aasm_state[1] == "approved"'
        AND id = 0
    SQL
    expect(data).to include("columns" => %w[new_state same_state field], "rows" => [],
                            "_untrusted_content_columns" => %w[new_state same_state field])
  end

  it "accepts literal PostgreSQL array paths into curated history" do
    data = run_tool("query_sql", sql: <<~SQL)
      SELECT object_changes #>> '{status,1}' AS new_state,
             jsonb_extract_path_text(object_changes, 'status', '0') AS old_state
      FROM versions WHERE id = 0
    SQL
    expect(data).to include("columns" => %w[new_state old_state], "rows" => [], "_untrusted_content_columns" => %w[new_state old_state])
  end

  it "allows reporting functions that inspect a value's type and size" do
    expect(run_tool("query_sql", sql: "SELECT pg_typeof(1)::text AS type, pg_column_size(1) AS bytes")).to include(
      "columns" => %w[type bytes], "rows" => [["integer", 4]]
    )
  end

  it "does not emit credentials from reporting SQL to the database logger" do
    canary = "hcb_amcp_#{'f' * 64}"
    output = StringIO.new
    logger = ActiveSupport::Logger.new(output)
    allow(ActiveRecord::Base).to receive(:logger).and_return(logger)
    expect(run_tool("query_sql", sql: "SELECT 42")).to include("rows" => [[42]])
    expect(output.string).to include("SELECT 42")
    expect(run_tool("query_sql", sql: "SELECT 1 WHERE 'Bearer #{canary}' IS NOT NULL", intent: canary, sequence_id: canary)).to include("rows" => [[1]])
    expect(output.string).not_to include(canary)
    expect(connection.tool_call_logs.last.as_json.to_json).not_to include(canary)
  end

  it "reads JSON scalar and table function results and keeps ordinality and predicates unlabeled" do
    sample = run_tool("query_sql", sql: <<~SQL)
      WITH history AS (
        SELECT COALESCE((SELECT object_changes FROM versions WHERE id = 0),
                        '{"aasm_state":["pending","approved"]}'::jsonb) AS changes
      )
      SELECT j.key, j.value #>> ARRAY['1'] AS new_state, j.ordinality,
             jsonb_path_exists(changes, '$.aasm_state[1]') AS found
      FROM history CROSS JOIN LATERAL jsonb_each(changes) WITH ORDINALITY AS j
    SQL
    expect(sample).to include("rows" => [["aasm_state", "approved", 1, true]], "_untrusted_content_columns" => %w[key new_state])
    expect(tool("query_sql", sql: "SELECT * FROM public.jsonb_each('{}'::jsonb)")).to include("isError" => true)
    expect(run_tool("query_sql", sql: "SELECT * FROM jsonb_to_record('{}'::jsonb) AS data(value text)")).to include("rows" => [[nil]])
  end

  it "merges content labels by output position for each allowed set operation" do
    %w[UNION UNION\ ALL INTERSECT EXCEPT].each do |operator|
      data = run_tool("query_sql", sql: <<~SQL)
        SELECT description AS first_label, 'static'::text AS second_label, id AS number FROM events
        #{operator}
        SELECT 'static', name, id FROM events
      SQL
      expect(data).to include("columns" => %w[first_label second_label number], "_untrusted_content_columns" => %w[first_label second_label])
    end
  end

  it "labels string expressions but not predicate-only references" do
    data = run_tool("query_sql", sql: <<~SQL)
      SELECT CASE WHEN id > 0 THEN COALESCE(NULLIF(name, ''), description) || '!' ELSE 'static' END AS label,
             CONCAT(LEFT(TRIM(name), 3), RIGHT(REPLACE(name, 'a', 'b'), 3), SUBSTRING(name FROM 2)) AS formatted,
             CASE WHEN name = 'Workshop' THEN id ELSE 0 END AS number,
             (name IS NOT NULL) AS present
      FROM events LIMIT 5
    SQL
    expect(data.fetch("_untrusted_content_columns")).to eq(%w[label formatted])
  end

  it "distinguishes aggregates carrying text from numeric results" do
    data = run_tool("query_sql", sql: <<~SQL)
      SELECT STRING_AGG(name, ', ' ORDER BY id) AS names, MAX(name) AS last_name,
             ARRAY_AGG(name) AS name_array, JSON_AGG(name) AS name_json, JSONB_AGG(name) AS name_jsonb,
             COUNT(name) AS total, AVG(id) AS average, SUM(id) AS sum, MAX(created_at) AS latest
      FROM events
    SQL
    expect(data.fetch("_untrusted_content_columns")).to eq(%w[names last_name name_array name_json name_jsonb])
    expect(tool("query_sql", sql: "SELECT public.string_agg(name, ', ') FROM events")).to include("isError" => true)
  end

  it "resolves implicit names through nested derived tables and chained CTEs" do
    data = run_tool("query_sql", sql: <<~SQL)
      WITH first AS (SELECT coalesce(name, 'static'), id FROM events),
           second AS (SELECT coalesce AS label, id FROM (SELECT * FROM (SELECT * FROM first) inner_query) outer_query)
      SELECT (SELECT label) AS scalar_label, id FROM second
    SQL
    expect(data).to include("columns" => %w[scalar_label id], "_untrusted_content_columns" => ["scalar_label"])
  end

  it "supports correlated scalar subqueries and labels untrusted scalar results" do
    data = run_tool("query_sql", sql: <<~SQL)
      SELECT id,
             (SELECT COUNT(*) FROM disbursements WHERE event_id = events.id) AS disb_count,
             (SELECT name) AS organization
      FROM events ORDER BY id LIMIT 5
    SQL
    expect(data).to include("columns" => %w[id disb_count organization], "_untrusted_content_columns" => ["organization"])
    expect(run_tool("query_sql", sql: "SELECT (SELECT 1 WHERE false) AS empty_result").fetch("rows")).to eq([[nil]])
  end

  it "applies the same read-only and allowlist rules inside scalar subqueries" do
    [
      "SELECT (SELECT COUNT(*) FROM api_tokens)",
      "SELECT (SELECT birthday_ciphertext FROM users LIMIT 1)",
      "SELECT (SELECT id FROM events LIMIT 1 FOR UPDATE)",
    ].each do |sql|
      expect(tool("query_sql", sql:)).to include("isError" => true)
    end
  end

  it "runs subquery predicates, nested CTEs, and named windows on curated projections" do
    data = run_tool("query_sql", sql: <<~SQL)
      WITH sample AS (
        WITH input AS (SELECT id, name FROM events UNION ALL VALUES (-2, 'alpha'), (-1, 'beta'))
        SELECT id, name FROM input WHERE id IN (SELECT id FROM input WHERE id < 0)
      )
      SELECT id, SUM(id) OVER w AS running_sum, FIRST_VALUE(name) OVER w AS first_name,
             name IN (SELECT name FROM sample) AS matched
      FROM sample WINDOW w AS (ORDER BY id) ORDER BY id
    SQL
    expect(data).to include("rows" => [[-2, "-2.0", "alpha", true], [-1, "-3.0", "alpha", true]], "_untrusted_content_columns" => ["first_name"])
    expect(run_tool("query_sql", sql: "SELECT id FROM events WHERE id IN (SELECT id FROM events WHERE false)")).to include("rows" => [])
  end

  it "keeps content labels through string transforms and ordered aggregates" do
    data = run_tool("query_sql", sql: <<~SQL)
      WITH sample AS (SELECT name FROM events WHERE false UNION ALL VALUES ('one'), ('two'))
      SELECT STRING_AGG(name, ',' ORDER BY name) AS strings, ARRAY_AGG(name ORDER BY name) AS names,
             JSON_AGG(name ORDER BY name) AS json_names,
             SUBSTRING(CONCAT(MIN(name), '-' || MAX(name)) FROM 1 FOR 5) AS excerpt
      FROM sample
    SQL
    expect(data.fetch("rows").sole).to eq(["one,two", "{one,two}", '["one", "two"]', "one-t"])
    expect(data.fetch("_untrusted_content_columns")).to eq(%w[strings names json_names excerpt])
  end

  it "queries curated affiliation and referral attribution fields" do
    affiliations = run_tool("query_sql", sql: "SELECT * FROM event_affiliations WHERE id = 0")
    expect(affiliations).to include("columns" => %w[id affiliable_type affiliable_id name created_at updated_at], "rows" => [])
    referrals = run_tool("query_sql", sql: "SELECT a.referral_program_id, COUNT(*) AS attributions FROM referral_attributions a JOIN referral_programs p ON p.id = a.referral_program_id GROUP BY a.referral_program_id")
    expect(referrals.fetch("columns")).to eq(%w[referral_program_id attributions])
  end

  it "projects typed version diffs before any query can read the underlying history" do
    expect(run_tool("query_sql", sql: "SELECT item_type, item_id, event, object_changes FROM versions").fetch("columns")).to include("object_changes")
    connection = ActiveRecord::Base.connection
    changes = {
      amount_cents: [100, 200], cards_locked: [nil, true], api_key: ["secret", "another"], address_line1: ["private", "another"],
      description: ["old", "new"], aasm_state: ["pending", "approved"], financially_frozen: [true, false],
    }
    projection = AdminMcp::SqlReader.safe_version_changes_projection
    [changes, { amount_cents: [100, { api_key: "secret" }], cards_locked: ["private", false] }, nil].zip(
      [{
        "amount_cents" => [100, 200], "cards_locked" => [nil, true], "description" => ["old", "new"],
        "aasm_state" => ["pending", "approved"], "financially_frozen" => [true, false],
      }, {}, {}]
    ).each do |raw, expected|
      quoted = connection.quote(raw.to_json)
      result = connection.select_value("SELECT #{projection} FROM (SELECT #{quoted}::jsonb AS object_changes) AS versions")
      expect(JSON.parse(result)).to eq(expected)
    end
  end

  it "supports recursive queries, full-text search, range predicates and built-in reporting types" do
    sql = <<~SQL
      WITH RECURSIVE series(n) AS (
        VALUES (1) UNION ALL SELECT n + 1 FROM series WHERE n < 3
      )
      SELECT sum(n) AS total,
             to_tsvector('simple', 'workshop supplies') @@ to_tsquery('simple', 'workshop') AS matches,
             (date '2026-05-01', date '2026-05-03') OVERLAPS (date '2026-05-02', date '2026-05-04') AS overlaps,
             lower('[1,4)'::int4range) AS range_start
      FROM series
    SQL
    expect(run_tool("query_sql", sql:)).to include("rows" => [[6, true, true, 1]])
    expect(run_tool("query_sql", sql: "WITH RECURSIVE a(label) AS (SELECT name FROM events UNION ALL SELECT label FROM a WHERE false) SELECT label::varchar(200) FROM a").fetch("_untrusted_content_columns")).to include("label")
  end

  it "tracks content in previously unlisted table functions with declared output columns" do
    sql = "SELECT j.org FROM events AS e CROSS JOIN LATERAL json_to_record(json_build_object('org', e.name)) AS j(org text)"
    expect(run_tool("query_sql", sql:)).to include("columns" => ["org"], "_untrusted_content_columns" => ["org"])
  end

  it "rejects writes, credential relations, sensitive columns, and non-reporting SQL" do
    [
      "DELETE FROM events", "UPDATE users SET access_level = 2", "SELECT 1; SELECT 2",
      "SELECT COUNT(*) FROM api_tokens", "SELECT COUNT(*) FROM public.events",
      "SELECT session_token_ciphertext FROM session_activity", "SELECT token_ciphertext FROM api_authorizations",
      "SELECT object FROM versions", "SELECT tin_hash FROM tax_forms",
      "SELECT id FROM users WHERE birthday_ciphertext IS NOT NULL", "SELECT pg_sleep(9)",
      "WITH updated AS (DELETE FROM events RETURNING id) SELECT id FROM updated",
      "SELECT id INTO new_table FROM events", "SELECT id FROM events FOR UPDATE",
      "SELECT id FROM events WHERE id IN (SELECT id FROM api_tokens)",
      "SELECT id FROM events WHERE EXISTS (SELECT id FROM public.events)",
      "SELECT id FROM events WHERE EXISTS (WITH events AS (SELECT id FROM api_tokens) SELECT id FROM events)",
      "WITH sample AS (SELECT id FROM pg_class), pg_class AS (SELECT 1 AS id) SELECT id FROM sample",
      "SELECT pg_catalog.current_setting('search_path')", "SELECT set_config('statement_timeout', '0', true)",
      "SELECT query_to_xml('SELECT * FROM users', true, false, '')", "SELECT 0::regclass",
      "SELECT nextval('events_id_seq')", "SELECT CURRENT_USER", "SELECT ts_stat('SELECT NULL::tsvector')",
      "SELECT table_to_xml('events', true, false, '')", "SELECT ts_rewrite('workshop'::tsquery, 'SELECT 1')",
      "WITH RECURSIVE q(n) AS (SELECT n FROM pg_catalog.pg_class) SELECT n FROM q",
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
    expect(result).to include("status" => "pending", "approval_url" => admin_mcp_approval_url(batch))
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
