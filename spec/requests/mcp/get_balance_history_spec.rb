# frozen_string_literal: true

require "rails_helper"

RSpec.describe "MCP get_balance_history", type: :request do
  let(:user) { create(:user) }
  let(:event) { create(:event, name: "Hack Club HQ", created_at: Time.zone.local(2025, 1, 1)) }
  let(:token) { create(:api_token, user:, scopes: "mcp") }

  before do
    travel_to Time.zone.local(2026, 3, 20, 12)
    create(:organizer_position, user:, event:)
  end

  def mcp(method, params = {}, token: self.token)
    headers = { "Content-Type" => "application/json", "Accept" => "application/json, text/event-stream" }
    headers["Authorization"] = "Bearer #{token.plaintext_token}" if token
    post("/mcp", params: { jsonrpc: "2.0", id: 1, method:, params: }.to_json, headers:)
    response.parsed_body
  end

  def call_tool(name, arguments = {}, **options)
    mcp("tools/call", { name:, arguments: }, **options)["result"]
  end

  def get_balance_history(organization_id: event.public_id, **arguments)
    call_tool("get_balance_history", { organization_id:, **arguments })
  end

  # An item on the organization's ledger, as Ledger#balance_by_date's spec makes them.
  def add_item(amount_cents, datetime:, ledger: event.ledger)
    item = create(:ledger_item)
    Ledger::Mapping.create!(ledger:, ledger_item: item, on_primary_ledger: true)
    item.update_columns(amount_cents:, datetime:, ct_count: 1)
  end

  def points(result)
    result.dig("structuredContent", "balances").to_h { |point| [point["date"], point["balance_cents"]] }
  end

  it "gives the balance at the end of each day, carrying it over days without activity" do
    add_item(100_00, datetime: Time.zone.local(2026, 3, 1, 9))
    add_item(-30_00, datetime: Time.zone.local(2026, 3, 3, 17))
    add_item(-80_00, datetime: Time.zone.local(2026, 3, 5, 12))
    add_item(5_00, datetime: Time.zone.local(2026, 3, 20, 9))
    create(:event).then { |other| add_item(999_00, datetime: Time.zone.local(2026, 3, 2, 9), ledger: other.ledger) }

    result = get_balance_history(start_date: "2026-02-28", end_date: "2026-03-06")

    expect(result["isError"]).to be_falsey
    expect(result["structuredContent"]).to include(
      "organization"         => hash_including("id" => event.public_id),
      "start_date"           => "2026-02-28",
      "end_date"             => "2026-03-06",
      "interval"             => "day",
      "ledger_balance_cents" => -5_00
    )
    expect(points(result)).to eq(
      "2026-02-28" => 0,
      "2026-03-01" => 100_00,
      "2026-03-02" => 100_00,
      "2026-03-03" => 70_00,
      "2026-03-04" => 70_00,
      "2026-03-05" => -10_00,
      "2026-03-06" => -10_00
    )
  end

  it "defaults to the last year (from when the organization was created), by month" do
    add_item(100_00, datetime: Time.zone.local(2025, 2, 10))
    add_item(50_00, datetime: Time.zone.local(2025, 6, 15))
    add_item(-20_00, datetime: Time.zone.local(2026, 3, 19))

    result = get_balance_history

    expect(result["structuredContent"]).to include("start_date" => "2025-03-20", "end_date" => "2026-03-20", "interval" => "month", "ledger_balance_cents" => 130_00)
    balances = points(result)
    expect(balances.keys.first(2)).to eq(%w[2025-03-31 2025-04-30])
    expect(balances.keys.last(2)).to eq(%w[2026-02-28 2026-03-20])
    expect(balances.size).to eq(13)
    expect(balances.values_at("2025-03-31", "2025-06-30", "2026-02-28", "2026-03-20")).to eq([100_00, 150_00, 150_00, 130_00])

    young = create(:event, created_at: Time.zone.local(2026, 3, 1))
    create(:organizer_position, user:, event: young)
    expect(get_balance_history(organization_id: young.public_id)["structuredContent"]).to include("start_date" => "2026-03-01", "interval" => "day")
  end

  it "defaults to the year before end_date when that's before the organization was created" do
    add_item(100_00, datetime: Time.zone.local(2025, 2, 10))

    result = get_balance_history(end_date: "2024-12-31")

    expect(result["isError"]).to be_falsey
    expect(result["structuredContent"]).to include("start_date" => "2023-12-31", "end_date" => "2024-12-31", "interval" => "month", "ledger_balance_cents" => 100_00)
    balances = points(result)
    expect(balances.size).to eq(13)
    expect(balances.keys.first).to eq("2023-12-31")
    expect(balances.keys.last).to eq("2024-12-31")
    expect(balances.values.uniq).to eq([0])

    # The day the organization was created is still a valid start.
    expect(get_balance_history(end_date: "2025-01-01")["structuredContent"]).to include("start_date" => "2025-01-01", "end_date" => "2025-01-01", "interval" => "day")
  end

  it "groups by week, ending on Sunday, and counts dates after today as today" do
    add_item(10_00, datetime: Time.zone.local(2026, 3, 4))
    add_item(10_00, datetime: Time.zone.local(2026, 3, 10))

    result = get_balance_history(start_date: "2026-03-04", end_date: "2027-01-01", interval: "week")

    expect(result["structuredContent"]).to include("end_date" => "2026-03-20", "interval" => "week")
    expect(points(result)).to eq("2026-03-08" => 10_00, "2026-03-15" => 20_00, "2026-03-20" => 20_00)
  end

  it "refuses bad dates, intervals and too many points" do
    {
      { start_date: "March 1" }                            => "start_date must be an ISO 8601 date",
      { end_date: "2026-02-30" }                           => "end_date must be an ISO 8601 date",
      { start_date: "2026-03-10", end_date: "2026-03-01" } => "is after end_date",
      { interval: "year" }                                 => "/interval` is not one of",
      { start_date: "2024-01-01", interval: "day" }        => "more than 400 points"
    }.each do |arguments, message|
      result = get_balance_history(**arguments)

      expect(result["isError"]).to be(true), arguments.to_s
      expect(result.dig("content", 0, "text")).to include(message)
    end
  end

  it "refuses organizations the user isn't on, even for admins, and unknown IDs" do
    other = create(:event)
    add_item(100_00, datetime: Time.zone.local(2026, 3, 1), ledger: other.ledger)

    result = get_balance_history(organization_id: other.public_id)
    expect(result["isError"]).to be(true)
    expect(result.dig("content", 0, "text")).to eq("You don't have permission to do that.")

    user.update!(access_level: :admin)
    expect(get_balance_history(organization_id: other.public_id).dig("content", 0, "text")).to eq("You don't have permission to do that.")

    expect(get_balance_history(organization_id: "org_nope").dig("content", 0, "text")).to start_with("Not found")
  end
end
