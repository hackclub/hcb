# frozen_string_literal: true

require "rails_helper"

RSpec.describe "MCP list_transactions summary and group_by", type: :request do
  let(:user) { create(:user) }
  let(:event) { create(:event, name: "Hack Club HQ") }
  let(:token) { create(:api_token, user:, scopes: "mcp") }

  before { create(:organizer_position, user:, event:) }

  def call_tool(name, arguments = {})
    headers = { "Content-Type" => "application/json", "Accept" => "application/json, text/event-stream", "Authorization" => "Bearer #{token.plaintext_token}" }
    post("/mcp", params: { jsonrpc: "2.0", id: 1, method: "tools/call", params: { name:, arguments: } }.to_json, headers:)
    response.parsed_body["result"]
  end

  def list(arguments = {})
    result = call_tool("list_transactions", { organization_id: event.public_id }.merge(arguments))
    expect(result["isError"]).to be_falsey, result.dig("content", 0, "text")
    result["structuredContent"]
  end

  def create_transaction(amount_cents: -1234, memo: "Test transaction", date: Date.current, event: self.event)
    ct = create(:canonical_transaction, amount_cents:, memo:, date:)
    create(:canonical_event_mapping, event:, canonical_transaction: ct)
    hcb_code = ct.reload.local_hcb_code

    Ledger::Mapping.map_primary!(ledger: event.ledger, ledger_item: hcb_code.ledger_item, mapped_by: Ledger::Mapper::SYSTEM)
    hcb_code.ledger_item.update_columns(datetime: date.to_time)

    hcb_code
  end

  def create_card_charge(network_id:, name:, **options)
    raw = create(:raw_pending_stripe_transaction)
    raw.update!(stripe_transaction: raw.stripe_transaction.deep_merge("merchant_data" => { "name" => name }))
    raw.card_charge.update_columns(merchant_network_id: network_id)
    create_transaction(**options).tap do |hcb_code|
      hcb_code.ledger_item.update_columns(linked_object_type: "CardCharge", linked_object_id: raw.card_charge.id)
    end
  end

  def count_queries(&block)
    count = 0
    counter = ->(*, payload) { count += 1 unless payload[:name].to_s.match?(/SCHEMA|TRANSACTION/) }
    ActiveSupport::Notifications.subscribed(counter, "sql.active_record", &block)
    count
  end

  it "totals every matching transaction, not just the page" do
    create_transaction(amount_cents: 5000)
    create_transaction(amount_cents: -1200)
    create_transaction(amount_cents: -300)
    create_transaction(amount_cents: -999, event: create(:event)) # another organization's

    content = list(limit: 1)

    expect(content["transactions"].size).to eq(1)
    expect(content["summary"]).to eq("count" => 3, "total_cents" => 3500, "incoming_cents" => 5000, "outgoing_cents" => -1500)
    expect(content).not_to have_key("groups")
  end

  it "applies the query filter to the totals" do
    create_transaction(amount_cents: -1000, memo: "Pizza night")
    create_transaction(amount_cents: -2500, memo: "Pizza lunch")
    create_transaction(amount_cents: -700, memo: "Stickers")

    summary = list(query: { memo: { "$search": "pizza" } })["summary"]

    expect(summary).to include("count" => 2, "total_cents" => -3500)
  end

  it "returns only the totals with a limit of 0" do
    create_transaction

    content = list(limit: 0, group_by: "month")

    expect(content["transactions"]).to eq([])
    expect(content).not_to include("has_more", "next_offset")
    expect(content["summary"]).to include("count" => 1)
    expect(content["groups"]).to eq([{ "key" => Date.current.strftime("%Y-%m"), "label" => Date.current.strftime("%Y-%m"), "count" => 1, "total_cents" => -1234, "incoming_cents" => 0, "outgoing_cents" => -1234 }])
  end

  it "returns the totals with a limit of 0 whatever the offset" do
    create_transaction

    expect(list(limit: 0, offset: 5)["summary"]).to include("count" => 1, "total_cents" => -1234)
  end

  it "totals only the first page, unless grouping" do
    create_transaction(amount_cents: -100)
    create_transaction(amount_cents: -200)

    first = list(limit: 1)
    second = list(limit: 1, offset: first["next_offset"])
    grouped = list(limit: 1, offset: 1, group_by: "type")

    expect(first).to include("has_more" => true, "next_offset" => 1)
    expect(first["summary"]).to include("count" => 2, "total_cents" => -300)
    expect(second["has_more"]).to be(false)
    expect(second["transactions"].size).to eq(1)
    expect(second).not_to have_key("summary")
    expect(grouped["summary"]).to include("count" => 2, "total_cents" => -300)
    expect(grouped["groups"].sole).to include("count" => 2, "total_cents" => -300)
  end

  it "groups by category, with the category list_transactions shows" do
    food = create_transaction(amount_cents: -4000)
    TransactionCategoryService.new(model: food.canonical_transactions.sole).set!(slug: "food-fun")
    TransactionCategoryService.new(model: create(:canonical_pending_transaction, ledger_item: food.ledger_item)).set!(slug: "benefits")
    create_transaction(amount_cents: -1000)

    groups = list(group_by: "category")["groups"]

    expect(groups).to eq([
                           { "key" => "food-fun", "label" => "Food / fun", "count" => 1, "total_cents" => -4000, "incoming_cents" => 0, "outgoing_cents" => -4000 },
                           { "key" => nil, "label" => "Uncategorized", "count" => 1, "total_cents" => -1000, "incoming_cents" => 0, "outgoing_cents" => -1000 },
                         ])
    expect(list(query: { category: "food-fun" })["summary"]["total_cents"]).to eq(-4000)
    # The filter also matches the pending transaction's category, which isn't the one shown
    expect(list(query: { category: "benefits" })["summary"]["count"]).to eq(1)
  end

  it "groups by tag with keys the tag filter takes, counting a transaction toward each of its tags" do
    travel = create(:tag, event:, label: "Travel")
    food = create(:tag, event:, label: "Food")
    both = create_transaction(amount_cents: -3000)
    [travel, food].each { |tag| Ledger::Item::Tag.create!(ledger_item: both.ledger_item, tag:) }
    create_transaction(amount_cents: -500)

    groups = list(group_by: "tag")["groups"].index_by { |group| group["key"] }

    expect(groups.keys).to contain_exactly(travel.public_id, food.public_id, nil)
    expect(groups[travel.public_id]).to include("label" => "Travel", "total_cents" => -3000)
    expect(groups[nil]).to include("label" => "Untagged", "total_cents" => -500)
  end

  it "groups by author and by type" do
    create_transaction(amount_cents: -800).ledger_item.update_columns(author_id: user.id)
    create_transaction(amount_cents: -200)

    by_author = list(group_by: "author")["groups"].index_by { |group| group["key"] }
    by_type = list(group_by: "type")["groups"]

    expect(by_author[user.slug]).to include("label" => user.name, "total_cents" => -800)
    expect(by_author[nil]).to include("label" => "No author", "total_cents" => -200)
    expect(by_type.sum { |group| group["count"] }).to eq(2)
  end

  it "groups checks from either provider as mailed_check" do
    create_transaction(amount_cents: -500).ledger_item.update_columns(linked_object_type: "Check")
    create_transaction(amount_cents: -700).ledger_item.update_columns(linked_object_type: "IncreaseCheck")
    create_transaction(amount_cents: 300).ledger_item.update_columns(linked_object_type: "IncreaseCheck")
    create_transaction(amount_cents: -100)

    groups = list(group_by: "type")["groups"]

    expect(groups).to eq([
                           { "key" => "mailed_check", "label" => "Mailed check", "count" => 3, "total_cents" => -900, "incoming_cents" => 300, "outgoing_cents" => -1200 },
                           { "key" => nil, "label" => "Other", "count" => 1, "total_cents" => -100, "incoming_cents" => 0, "outgoing_cents" => -100 },
                         ])
  end

  it "groups by merchant, named like a card charge's merchant" do
    allow(YellowPages::Merchant).to receive(:lookup).and_return(double(name: nil))
    allow(YellowPages::Merchant).to receive(:lookup).with(network_id: "12345").and_return(double(name: "Corner Bakery"))
    create_transaction(amount_cents: -650).ledger_item.update_columns(linked_object_type: "CardCharge", linked_object_id: CardCharge.create!(merchant_network_id: "12345").id)
    create_transaction(amount_cents: -100)

    groups = list(group_by: "merchant")["groups"]

    expect(groups.first).to include("key" => "12345", "label" => "Corner Bakery", "total_cents" => -650)
    expect(groups.last).to include("key" => nil, "label" => "No merchant")
  end

  it "names merchants YellowPages doesn't know from their newest charge among the matching transactions" do
    create_card_charge(network_id: "UNKNOWN1", name: "OLD NAME", amount_cents: -900)
    create_card_charge(network_id: "UNKNOWN1", name: "BAGEL SHOP", amount_cents: -100)
    create_card_charge(network_id: "UNKNOWN2", name: "TACO STAND", amount_cents: -300)
    create_card_charge(network_id: "UNKNOWN1", name: "ELSEWHERE", event: create(:event)) # another organization's

    groups = list(group_by: "merchant")["groups"]

    expect(groups.map { |group| group.values_at("key", "label", "count", "total_cents") }).to eq([
                                                                                                   ["UNKNOWN1", "Bagel Shop", 2, -1000],
                                                                                                   ["UNKNOWN2", "Taco Stand", 1, -300],
                                                                                                 ])
  end

  it "names merchants in the same number of queries however many there are" do
    create_card_charge(network_id: "UNKNOWN0", name: "MERCHANT 0")
    list(limit: 0, group_by: "merchant") # warm up
    one = count_queries { list(limit: 0, group_by: "merchant") }

    (1..4).each { |n| create_card_charge(network_id: "UNKNOWN#{n}", name: "MERCHANT #{n}") }
    groups = nil
    five = count_queries { groups = list(limit: 0, group_by: "merchant")["groups"] }

    expect(groups.pluck("label")).to eq(["Merchant 0", "Merchant 1", "Merchant 2", "Merchant 3", "Merchant 4"])
    expect(five).to eq(one)
  end

  it "groups by month, oldest first" do
    create_transaction(amount_cents: -100, date: Date.new(2026, 1, 15))
    create_transaction(amount_cents: -200, date: Date.new(2026, 3, 2))

    groups = list(group_by: "month")["groups"]

    expect(groups.pluck("key")).to eq(%w[2026-01 2026-03])
  end

  it "totals across all of the user's organizations without organization_id" do
    other = create(:event)
    create(:organizer_position, user:, event: other)
    create_transaction(amount_cents: -100)
    create_transaction(amount_cents: -200, event: other)
    create_transaction(amount_cents: -400, event: create(:event)) # not the user's

    result = call_tool("list_transactions", { limit: 0 })

    expect(result.dig("structuredContent", "summary")).to include("count" => 2, "total_cents" => -300)
  end

  it "says how many groups there were when it cuts them off" do
    stub_const("McpService::TransactionSummary::MAX_GROUPS", 1)
    create_transaction(amount_cents: -100, date: Date.new(2026, 1, 15))
    create_transaction(amount_cents: -200, date: Date.new(2026, 3, 2))

    content = list(group_by: "month")

    expect(content["groups"].pluck("key")).to eq(["2026-03"]) # the newest
    expect(content["has_more_groups"]).to be(true)
  end

  it "refuses organizations the user isn't in" do
    result = call_tool("list_transactions", { organization_id: create(:event).public_id, group_by: "month" })

    expect(result["isError"]).to be(true)
  end
end
