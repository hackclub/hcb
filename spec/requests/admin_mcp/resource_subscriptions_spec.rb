# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Admin MCP resource subscriptions", type: :request do
  let(:user) { create(:user, :make_admin) }
  let(:credentials) { AdminMcp::Connection.generate_for(user:, name: "Resource subscriber") }
  let(:connection) { credentials.first }
  let(:bearer) { "Bearer #{credentials.last}" }
  let(:metrics) { "hcb://metrics/summary" }

  before { stub_const("AdminMcpController::POLL_COUNT", 1) }

  def rpc(method, params = {}, session: nil)
    headers = { "Content-Type" => "application/json", "Authorization" => bearer }
    headers["Mcp-Session-Id"] = session if session
    post "/admin/mcp", params: { jsonrpc: "2.0", id: 1, method:, params: }.to_json, headers: headers
    expect(response).to have_http_status(:ok)
    response.parsed_body
  end

  def read_stream(authorization: bearer, session: nil)
    headers = { "Accept" => "text/event-stream", "Origin" => "https://inspector.example", "Authorization" => authorization }
    headers["Mcp-Session-Id"] = session if session
    get "/admin/mcp", headers:
  end

  def notifications
    response.body.lines.grep(/^data: /).map { |line| JSON.parse(line.delete_prefix("data: ")) }
  end

  it "advertises subscriptions and emits one update only on a changed snapshot in the matching session" do
    params = { protocolVersion: "2025-06-18", capabilities: {}, clientInfo: { name: "spec", version: "1" } }
    expect(rpc("initialize", params).dig("result", "capabilities", "resources", "subscribe")).to eq(true)
    session = response.headers.fetch("Mcp-Session-Id")
    expect(rpc("resources/subscribe", { uri: metrics }, session:)).to include("result" => {})
    read_stream(session:)
    expect(response).to have_http_status(:ok)
    expect(response.media_type).to eq("text/event-stream")
    expect(response.headers["Access-Control-Allow-Origin"]).to eq("*")
    expect(notifications).to be_empty

    create(:event)
    read_stream(session: SecureRandom.uuid)
    expect(notifications).to be_empty
    read_stream(session:)
    expect(notifications).to eq([{ "jsonrpc" => "2.0", "method" => "notifications/resources/updated", "params" => { "uri" => metrics } }])
    read_stream(session:)
    expect(notifications).to be_empty

    expect(rpc("resources/unsubscribe", { uri: metrics }, session:)).to include("result" => {})
    create(:event)
    read_stream(session:)
    expect(notifications).to be_empty
  end

  it "rejects unknown or unauthorized resources and drops subscriptions whose authorization changes" do
    organization = create(:event)
    other = create(:event)
    connection.update!(scoped_records: { event_ids: [organization.id] })
    uri = "hcb://events/#{organization.id}"
    %w[resources/subscribe resources/unsubscribe].each do |method|
      ["hcb://unknown", "hcb://events/#{other.id}"].each do |blocked_uri|
        expect(rpc(method, { uri: blocked_uri })).to include("error")
      end
    end
    expect(rpc("resources/subscribe", { uri: })["result"]).to eq({})
    organization.update!(name: "Changed workshop")
    connection.update!(scoped_records: { event_ids: [] })
    read_stream
    expect(notifications).to be_empty
    expect(connection.resource_subscriptions).to be_empty
  end

  it "requires a bearer for SSE and isolates subscriptions between connections" do
    expect(rpc("resources/subscribe", { uri: "hcb://triage" })["result"]).to eq({})
    expect(rpc("resources/subscribe", { uri: metrics })["result"]).to eq({})
    create(:event)
    other_token = AdminMcp::Connection.generate_for(user:, name: "Other subscriber").last
    read_stream(authorization: "Bearer #{other_token}")
    expect(notifications).to be_empty
    read_stream(authorization: nil)
    expect(response).to have_http_status(:unauthorized)
    expect(response.headers["WWW-Authenticate"]).to include('scope="admin_mcp"')

    delete "/admin/mcp", headers: { "Authorization" => bearer }
    expect(response).to have_http_status(:ok)
    expect(connection.resource_subscriptions).to be_empty
  end

  it "returns invalid params at the subscription limit and still allows renewal" do
    described_model = AdminMcp::ResourceSubscription
    described_model::MAX_PER_CONNECTION.times do |index|
      expect(rpc("resources/subscribe", { uri: metrics }, session: "session-#{index}")).to include("result" => {})
    end
    expect(rpc("resources/subscribe", { uri: metrics }, session: "session-0")).to include("result" => {})
    expect(rpc("resources/subscribe", { uri: metrics }, session: "overflow").fetch("error")).to include(
      "code" => -32602, "message" => "Invalid params",
      "data" => { "error" => "invalid_argument", "hint" => "Too many resource subscriptions for this connection" }
    )
    expect(connection.resource_subscriptions.count).to eq(described_model::MAX_PER_CONNECTION)
  end

  it "checks the event again after detecting an update but before emitting its URI" do
    organization = create(:event, is_public: false)
    uri = "hcb://events/#{organization.id}"
    expect(rpc("resources/subscribe", { uri: })).to include("result" => {})
    organization.update!(name: "Changed workshop")
    allow_any_instance_of(AdminMcp::ResourceSubscription).to receive(:changed?).and_wrap_original do |method, context|
      method.call(context).tap { connection.update!(scoped_records: { event_ids: [] }) }
    end

    read_stream
    expect(notifications).to be_empty
  end

  it "prunes a private event subscription if membership is removed between polls" do
    organization = create(:event, is_public: false)
    member = create(:organizer_position, event: organization, user:, role: :reader)
    connection.update!(pretend_is_not_admin: true)
    uri = "hcb://events/#{organization.id}"
    expect(rpc("resources/subscribe", { uri: })).to include("result" => {})
    stub_const("AdminMcpController::POLL_COUNT", 2)
    allow_any_instance_of(AdminMcpController).to receive(:sleep) do
      next if member.destroyed?

      member.delete
      organization.update_columns(name: "After removal")
    end

    read_stream
    expect(notifications).to be_empty
    expect(connection.resource_subscriptions).to be_empty
  end

  it "includes pending mailed checks, deposits and disbursements only when visible" do
    organization = create(:event, :with_positive_balance)
    check = IncreaseCheck.create!(event: organization, user:, memo: "Workshop", payment_for: "Supplies", amount: 4500,
                                  recipient_name: "Example Supplier", recipient_email: "vendor@example.com",
                                  address_line1: "123 Example Avenue", address_city: "San Francisco", address_state: "CA", address_zip: "94105")
    deposit_id = CheckDeposit.insert_all!([{ event_id: organization.id, created_by_id: user.id, amount_cents: 425, increase_status: "pending" }]).rows.sole.sole
    transfer = create(:disbursement, source_event: organization, aasm_state: "reviewing")
    uri = "hcb://money-movement/pending"
    read_pending = -> { JSON.parse(rpc("resources/read", { uri: }).dig("result", "contents", 0, "text")) }

    expect(read_pending.call).to include(
      "increase_checks" => [a_hash_including("id" => check.id)],
      "check_deposits"  => [a_hash_including("id" => deposit_id)],
      "disbursements"   => [a_hash_including("id" => transfer.id)]
    )
    connection.update!(scoped_records: { event_ids: [] })
    expect(read_pending.call).to include("increase_checks" => [], "check_deposits" => [], "disbursements" => [])
  end
end
