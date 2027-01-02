# frozen_string_literal: true

require "rails_helper"

RSpec.describe "MCP server", type: :request do
  let_it_be(:user) { create(:user) }
  let_it_be(:event) { create(:event, name: "Hack Club HQ") }
  # Per example: the plaintext token exists only on the object that created it.
  let(:token) { create(:api_token, user:, scopes: "mcp") }

  before_all { create(:organizer_position, user:, event:) }

  def mcp(method, params = {}, token: self.token)
    headers = { "Content-Type" => "application/json", "Accept" => "application/json, text/event-stream" }
    headers["Authorization"] = "Bearer #{token.plaintext_token}" if token
    post("/mcp", params: { jsonrpc: "2.0", id: 1, method:, params: }.to_json, headers:)
    response.parsed_body
  end

  def call_tool(name, arguments = {}, **options)
    mcp("tools/call", { name:, arguments: }, **options)["result"]
  end

  # POSTs a file to a receipt upload URL, as `curl -F "file=@receipt.png" "<url>"` would.
  def upload(url, file = fixture_file_upload("receipt.png", "image/png"))
    post(url, params: { file: })
    response.parsed_body
  end

  def create_transaction(amount_cents: -1234, memo: "Test transaction", event: self.event)
    ct = create(:canonical_transaction, amount_cents:, memo:, date: Date.current)
    create(:canonical_event_mapping, event:, canonical_transaction: ct)
    hcb_code = ct.reload.local_hcb_code

    Ledger::Mapping.map_primary!(ledger: event.ledger, ledger_item: hcb_code.ledger_item, mapped_by: Ledger::Mapper::SYSTEM)

    hcb_code
  end

  it "requires a token, and says where to get one" do
    mcp("tools/list", token: nil)

    expect(response).to have_http_status(:unauthorized)
    expect(response.headers["WWW-Authenticate"]).to include('resource_metadata="http://www.example.com/.well-known/oauth-protected-resource/mcp"', 'scope="mcp"')
    expect(response.parsed_body["error_description"]).to include(McpController::SETUP_GUIDE_URL)
  end

  it "sends someone opening /mcp in a browser to the setup guide, without a cache serving that to MCP clients" do
    get "/mcp", headers: { "Accept" => "text/html,application/xhtml+xml,*/*;q=0.8" }

    expect(response).to have_http_status(:found)
    expect(response).to redirect_to(McpController::SETUP_GUIDE_URL)
    expect(response.headers["Vary"]).to include("Accept", "Authorization")
    expect(response.headers["Cache-Control"]).to eq("no-store")

    head "/mcp", headers: { "Accept" => "TEXT/HTML" }
    expect(response).to redirect_to(McpController::SETUP_GUIDE_URL)
  end

  it "still answers MCP clients with a 401, whatever they accept" do
    [
      [:get, { "Accept" => "text/event-stream" }],
      [:get, { "Accept" => "text/event-stream, text/html;q=0.1" }],
      [:get, { "Accept" => "*/*" }],
      [:get, {}],
      [:get, { "Accept" => "text/html", "Authorization" => "Bearer nope" }],
      [:post, { "Accept" => "text/html" }],
    ].each do |verb, headers|
      public_send(verb, "/mcp", headers:)

      expect(response).to have_http_status(:unauthorized), "#{verb} #{headers}"
      expect(response.headers["WWW-Authenticate"]).to include('scope="mcp"')
    end
  end

  it "refuses tokens without the mcp scope, like the v4 API's" do
    mcp("tools/list", token: create(:api_token, user:, scopes: "read write"))

    expect(response).to have_http_status(:unauthorized)
  end

  it "refuses tokens of locked users" do
    user.lock!

    mcp("tools/list")

    expect(response).to have_http_status(:unauthorized)
  end

  it "isn't usable on the v4 API" do
    get "/api/v4/user", headers: { "Authorization" => "Bearer #{token.plaintext_token}" }

    expect(response).to have_http_status(:unauthorized)
  end

  it "initializes" do
    body = mcp("initialize", { protocolVersion: "2025-06-18", capabilities: {}, clientInfo: { name: "rspec", version: "1.0" } })

    expect(response).to have_http_status(:ok)
    expect(body.dig("result", "serverInfo", "name")).to eq("hcb")
    expect(body.dig("result", "serverInfo")).not_to have_key("icons")
  end

  it "advertises light and dark HCB icons in serverInfo" do
    allow(Rails.application.config).to receive(:force_ssl).and_return(true)

    body = mcp("initialize", { protocolVersion: "2025-11-25", capabilities: {}, clientInfo: { name: "rspec", version: "1.0" } })
    icons = body.dig("result", "serverInfo", "icons")

    expect(icons).to contain_exactly(
      hash_including("src" => a_string_starting_with("https://").and(ending_with("/brand/hcb-icon-icon-original.svg")), "mimeType" => "image/svg+xml", "sizes" => ["any"], "theme" => "light"),
      hash_including("src" => a_string_starting_with("https://").and(ending_with("/brand/hcb-icon-icon-original.png")), "mimeType" => "image/png", "sizes" => ["512x512"], "theme" => "light"),
      hash_including("src" => a_string_starting_with("https://").and(ending_with("/brand/hcb-icon-icon-dark.svg")), "mimeType" => "image/svg+xml", "sizes" => ["any"], "theme" => "dark"),
      hash_including("src" => a_string_starting_with("https://").and(ending_with("/brand/hcb-icon-icon-dark.png")), "mimeType" => "image/png", "sizes" => ["512x512"], "theme" => "dark")
    )
    expect(mcp("server/discover").dig("result", "_meta", "io.modelcontextprotocol/serverInfo", "icons")).to eq(icons)
  end

  it "lists the tools" do
    names = mcp("tools/list").dig("result", "tools").map { |tool| tool["name"] }

    # The same tools whichever way the client uploads files. Each one has its own specs.
    expect(names).to eq(McpService::Server::TOOLS.map(&:name_value))
    expect(names).to match_array(McpService::Server::TOOLS_WITH_FILE_UPLOAD.map(&:name_value))
  end

  describe "list_organizations" do
    it "lists the user's organizations" do
      create(:event) # not a member

      result = call_tool("list_organizations")

      expect(result["isError"]).to be_falsey
      expect(result.dig("structuredContent", "organizations")).to contain_exactly(
        hash_including("id" => event.public_id, "name" => "Hack Club HQ", "role" => "manager")
      )
    end
  end

  describe "get_organization" do
    def get_organization(organization_id = event.public_id, **options)
      call_tool("get_organization", { organization_id: }, **options)
    end

    it "returns the organization's details and balances" do
      create_transaction(amount_cents: 5000)
      create(:organizer_position, event:, role: :reader)

      result = get_organization

      expect(result["isError"]).to be_falsey
      expect(result["structuredContent"]).to include(
        "id"                     => event.public_id,
        "name"                   => "Hack Club HQ",
        "slug"                   => event.slug,
        "role"                   => "manager",
        "balance_cents"          => event.balance_available,
        "ledger_balance_cents"   => event.ledger.balance_cents,
        "fees_owed_cents"        => [event.ledger.fronted_fee_balance_cents, 0].max,
        "pending_incoming_cents" => 0,
        "pending_outgoing_cents" => 0,
        "plan"                   => event.plan.label,
        "fee_percentage"         => (event.revenue_fee * 100).to_f,
        "member_count"           => 2,
        "created_at"             => event.created_at.iso8601
      )
    end

    it "finds the organization by its slug" do
      expect(get_organization(event.slug).dig("structuredContent", "id")).to eq(event.public_id)
    end

    it "shows the parent's ID, without listing sub-organizations to someone who can't see them" do
      parent = create(:event)
      event.update!(parent:)

      content = get_organization["structuredContent"]

      expect(content["parent_id"]).to eq(parent.public_id)
      expect(content).not_to have_key("sub_organizations")
    end

    it "lists the sub-organizations it isn't hiding" do
      allow_any_instance_of(Event).to receive(:subevents_enabled?).and_return(true)
      visible = create(:event, parent: event, name: "Team A")
      create(:event, parent: event, name: "Hidden team", hidden_at: Time.current)

      subs = get_organization.dig("structuredContent", "sub_organizations")

      expect(subs).to contain_exactly(hash_including("id" => visible.public_id, "name" => "Team A", "parent_id" => event.public_id))
    end

    it "refuses organizations the user isn't in" do
      result = get_organization(create(:event).public_id)

      expect(result["isError"]).to be(true)
      expect(result.dig("content", 0, "text")).to include("permission")
    end

    it "doesn't give admins their admin access" do
      user.update!(access_level: :admin)

      expect(get_organization(create(:event).public_id)["isError"]).to be(true)
    end

    it "says when the organization doesn't exist" do
      result = get_organization("org_nope")

      expect(result["isError"]).to be(true)
      expect(result.dig("content", 0, "text")).to include("Not found")
    end
  end

  describe "list_transactions" do
    it "lists the organization's transactions" do
      hcb_code = create_transaction(memo: "Pizza for the hackathon")

      result = call_tool("list_transactions", { organization_id: event.public_id })

      expect(result["isError"]).to be_falsey
      expect(result.dig("structuredContent", "transactions")).to contain_exactly(
        hash_including("id" => hcb_code.ledger_item.public_id, "amount_cents" => -1234, "memo" => "PIZZA FOR THE HACKATHON")
      )
    end

    it "pages with offset" do
      3.times { |i| create_transaction(memo: "Transaction #{i}") }

      first = call_tool("list_transactions", { organization_id: event.slug, limit: 2 })["structuredContent"]
      second = call_tool("list_transactions", { organization_id: event.slug, limit: 2, offset: first["next_offset"] })["structuredContent"]

      expect(first["transactions"].size).to eq(2)
      expect(first["has_more"]).to be(true)
      expect(second["transactions"].size).to eq(1)
      expect(second["has_more"]).to be(false)
      expect((first["transactions"] + second["transactions"]).map { |tx| tx["id"] }.uniq.size).to eq(3)
    end

    it "filters by date" do
      create_transaction(memo: "Old").ledger_item.update_columns(datetime: 1.month.ago)
      recent = create_transaction(memo: "Recent")

      result = call_tool("list_transactions", { organization_id: event.public_id, query: { datetime: { "$gte": 1.week.ago.to_date.iso8601 } } })

      expect(result.dig("structuredContent", "transactions").map { |tx| tx["id"] }).to eq([recent.ledger_item.public_id])
    end

    it "lists transactions from all of the user's organizations without organization_id" do
      other_event = create(:event)
      create(:organizer_position, user:, event: other_event, role: :reader)
      ours = [create_transaction, create_transaction(event: other_event)]
      create_transaction(event: create(:event)) # not a member

      result = call_tool("list_transactions")

      expect(result["isError"]).to be_falsey
      expect(result.dig("structuredContent", "transactions").map { |tx| tx["id"] }).to match_array(ours.map { |hcb_code| hcb_code.ledger_item.public_id })
      expect(result["structuredContent"]).not_to have_key("organization")
    end

    it "finds every transaction missing a receipt" do
      missing = create_transaction
      missing.ledger_item.update_columns(receipt_required: true)
      receipted = create_transaction
      receipted.ledger_item.update_columns(receipt_required: true, receipt_count: 1)
      create_transaction.ledger_item.update_columns(receipt_required: false)

      result = call_tool("list_transactions", { query: { receipt_required: true, receipt_count: 0, marked_no_or_lost_receipt_at: nil } })

      expect(result.dig("structuredContent", "transactions").map { |tx| tx["id"] }).to eq([missing.ledger_item.public_id])
    end

    it "filters by a tag's ID" do
      tag = create(:tag, event:)
      tagged = create_transaction
      Ledger::Item::Tag.create!(ledger_item: tagged.ledger_item, tag:)
      create_transaction

      result = call_tool("list_transactions", { organization_id: event.public_id, query: { tag: tag.public_id } })

      expect(result["isError"]).to be_falsey
      expect(result.dig("structuredContent", "transactions").map { |tx| tx["id"] }).to eq([tagged.ledger_item.public_id])
    end

    it "finds tags inside $or" do
      travel, food = create_list(:tag, 2, event:)
      ours = [travel, food].map do |tag|
        create_transaction.tap { |hcb_code| Ledger::Item::Tag.create!(ledger_item: hcb_code.ledger_item, tag:) }
      end
      create_transaction

      result = call_tool("list_transactions", { query: { "$or": [{ tag: travel.public_id }, { tag: { "$eq": food.public_id } }] } })

      expect(result.dig("structuredContent", "transactions").map { |tx| tx["id"] }).to match_array(ours.map { |hcb_code| hcb_code.ledger_item.public_id })
    end

    it "reads another organization's tag like one that doesn't exist" do
      tag = create(:tag)

      other_organizations = call_tool("list_transactions", { query: { tag: tag.public_id } })
      tag.destroy!
      unknown = call_tool("list_transactions", { query: { tag: tag.public_id } })

      expect(other_organizations["isError"]).to be(true)
      expect(other_organizations.dig("content", 0, "text")).to include("Unknown tag")
      expect(other_organizations["content"]).to eq(unknown["content"])
    end

    it "filters by type" do
      checks = %w[Check IncreaseCheck].map do |type|
        create_transaction.tap { |hcb_code| hcb_code.ledger_item.update_columns(linked_object_type: type) }
      end
      donation = create_transaction(amount_cents: 5000)
      donation.ledger_item.update_columns(linked_object_type: "Donation")
      create_transaction.ledger_item.update_columns(linked_object_type: "Wire")

      mailed_checks = call_tool("list_transactions", { query: { type: "mailed_check" } })
      checks_and_donations = call_tool("list_transactions", { query: { type: { "$in": %w[mailed_check donation] } } })

      expect(mailed_checks.dig("structuredContent", "transactions").map { |tx| tx["id"] }).to match_array(checks.map { |hcb_code| hcb_code.ledger_item.public_id })
      expect(checks_and_donations.dig("structuredContent", "transactions").map { |tx| tx["id"] }).to match_array([*checks, donation].map { |hcb_code| hcb_code.ledger_item.public_id })
    end

    it "gives each transaction the type its type filter takes" do
      check = create_transaction
      check.ledger_item.update_columns(linked_object_type: "IncreaseCheck")
      bank = create_transaction

      transactions = call_tool("list_transactions", { organization_id: event.public_id }).dig("structuredContent", "transactions").index_by { |tx| tx["id"] }

      expect(transactions[check.ledger_item.public_id]).to include("type" => "mailed_check", "type_label" => "Mailed check")
      expect(transactions[bank.ledger_item.public_id]).to include("type" => nil, "type_label" => "Bank account transaction")

      by_type = call_tool("list_transactions", { query: { type: transactions[check.ledger_item.public_id]["type"] } }).dig("structuredContent", "transactions")
      expect(by_type.map { |tx| tx["id"] }).to eq([check.ledger_item.public_id])
    end

    it "lists the types for an unknown one" do
      result = call_tool("list_transactions", { query: { type: "Outgoing ACH" } })

      expect(result["isError"]).to be(true)
      expect(result.dig("content", 0, "text")).to include('Unknown type: "Outgoing ACH"', "ach_transfer, mailed_check")
    end

    it "gives each transaction's author, category and tags in the shapes its filters take" do
      hcb_code = create_transaction
      TransactionCategoryService.new(model: hcb_code.canonical_transactions.sole).set!(slug: "food-fun")
      tag = create(:tag, event:, label: "Snacks")
      Ledger::Item::Tag.create!(ledger_item: hcb_code.ledger_item, tag:)
      hcb_code.ledger_item.update_columns(author_id: user.id)
      bare = create_transaction

      transactions = call_tool("list_transactions", { organization_id: event.public_id }).dig("structuredContent", "transactions").index_by { |tx| tx["id"] }

      expect(transactions[hcb_code.ledger_item.public_id]).to include(
        "author"   => { "slug" => user.slug, "name" => user.name },
        "category" => { "slug" => "food-fun", "label" => "Food / fun" },
        "tags"     => [{ "id" => tag.public_id, "label" => "Snacks" }]
      )
      expect(transactions[bare.ledger_item.public_id]).to include("author" => nil, "category" => nil, "tags" => [], "merchant" => nil)

      by_author = call_tool("list_transactions", { query: { author: user.slug } }).dig("structuredContent", "transactions")
      by_category = call_tool("list_transactions", { query: { category: "food-fun" } }).dig("structuredContent", "transactions")
      expect(by_author.map { |tx| tx["id"] }).to eq([hcb_code.ledger_item.public_id])
      expect(by_category.map { |tx| tx["id"] }).to eq([hcb_code.ledger_item.public_id])
    end

    it "gives a settled transaction's category over its pending one's" do
      both = create_transaction
      TransactionCategoryService.new(model: both.canonical_transactions.sole).set!(slug: "food-fun")
      TransactionCategoryService.new(model: create(:canonical_pending_transaction, ledger_item: both.ledger_item)).set!(slug: "benefits")
      pending_only = create_transaction
      TransactionCategoryService.new(model: create(:canonical_pending_transaction, ledger_item: pending_only.ledger_item)).set!(slug: "benefits")

      transactions = call_tool("list_transactions", { organization_id: event.public_id }).dig("structuredContent", "transactions").index_by { |tx| tx["id"] }

      expect(transactions[both.ledger_item.public_id]["category"]).to eq("slug" => "food-fun", "label" => "Food / fun")
      expect(transactions[pending_only.ledger_item.public_id]["category"]).to eq("slug" => "benefits", "label" => "Benefits")
    end

    it "names a card charge's merchant from YellowPages, or else as Stripe did" do
      known, unknown = %w[1234567890 UNKNOWN1].map do |network_id|
        charge = create(:raw_pending_stripe_transaction).card_charge # Stripe calls the merchant "merchant 1"
        charge.update_columns(merchant_network_id: network_id)
        hcb_code = create_transaction
        hcb_code.ledger_item.update_columns(linked_object_type: "CardCharge", linked_object_id: charge.id)
        hcb_code
      end

      transactions = call_tool("list_transactions", { organization_id: event.public_id }).dig("structuredContent", "transactions").index_by { |tx| tx["id"] }

      expect(transactions[known.ledger_item.public_id]["merchant"]).to eq("id" => "1234567890", "name" => "Rocket Rides")
      expect(transactions[unknown.ledger_item.public_id]["merchant"]).to eq("id" => "UNKNOWN1", "name" => "Merchant 1")

      by_merchant = call_tool("list_transactions", { query: { merchant: "UNKNOWN1" } }).dig("structuredContent", "transactions")
      expect(by_merchant.map { |tx| tx["id"] }).to eq([unknown.ledger_item.public_id])
    end

    it "explains an invalid query" do
      result = call_tool("list_transactions", { query: { password: "hunter2" } })

      expect(result["isError"]).to be(true)
      expect(result.dig("content", 0, "text")).to include("Invalid field name: password")
    end

    it "refuses organizations the user isn't in" do
      result = call_tool("list_transactions", { organization_id: create(:event).public_id })

      expect(result["isError"]).to be(true)
      expect(result.dig("content", 0, "text")).to include("permission")
    end

    # MCP tokens never carry the admin scopes, so an admin is a regular user here.
    it "refuses an admin organizations they aren't in" do
      admin = create(:user, :make_admin)
      token = create(:api_token, user: admin, scopes: "mcp")

      result = call_tool("list_transactions", { organization_id: create(:event).public_id }, token:)

      expect(result["isError"]).to be(true)
      expect(result.dig("content", 0, "text")).to include("permission")
    end
  end

  describe "list_filter_values" do
    before { allow(YellowPages::Merchant).to receive(:lookup).and_return(double(name: nil)) }

    def create_card_charge(network_id)
      create_transaction.ledger_item.update_columns(linked_object_type: "CardCharge", linked_object_id: CardCharge.create!(merchant_network_id: network_id).id)
    end

    def filter_values(organization_id = event.public_id)
      call_tool("list_filter_values", { organization_id: })
    end

    it "lists the values list_transactions' filters take" do
      user.update!(full_name: "Mona Manager")
      member = create(:user, full_name: "Abe Member")
      create(:organizer_position, user: member, event:, role: :reader)
      create(:organizer_position, event: create(:event)) # another organization's member
      snacks = create(:tag, event:, label: "Snacks")
      travel = create(:tag, event:, label: "Travel", sort_index: 0)
      create(:tag) # another organization's tag
      allow(YellowPages::Merchant).to receive(:lookup).with(network_id: "12345").and_return(double(name: "Corner Bakery"))
      create_card_charge("12345")

      result = filter_values

      expect(result["isError"]).to be_falsey
      values = result["structuredContent"]
      expect(values["organization"]).to include("id" => event.public_id)
      expect(values["you"]).to eq("slug" => user.slug, "name" => "Mona Manager")
      expect(values["users"]).to eq([{ "slug" => member.slug, "name" => "Abe Member" }, { "slug" => user.slug, "name" => "Mona Manager" }])
      expect(values["tags"]).to eq([{ "id" => travel.public_id, "label" => "Travel" }, { "id" => snacks.public_id, "label" => "Snacks" }])
      expect(values["merchants"]).to eq([{ "id" => "12345", "name" => "Corner Bakery" }])
      expect(values["has_more_merchants"]).to be(false)
      expect(values["categories"]).to include("slug" => "food-fun", "label" => TransactionCategory::Definition::ALL.fetch("food-fun").label)
    end

    it "lists HCB's internal categories only for its own organization" do
      hcb = create(:event, id: EventMappingEngine::EventIds::HACK_CLUB_BANK)
      create(:organizer_position, user:, event: hcb)
      internal = ["hcb-revenue", "stripe-fee-reimbursements", "stripe-service-fees"]
      categories = ->(organization) { filter_values(organization.public_id).dig("structuredContent", "categories").pluck("slug") }

      expect(categories.call(event) & internal).to be_empty
      expect(categories.call(hcb) & internal).to eq(internal)
    end

    it "lists a former member who authored one of the organization's transactions" do
      former_member = create(:user)
      create(:organizer_position, user: former_member, event:).destroy!
      create_transaction.ledger_item.update_columns(author_id: former_member.id)

      users = filter_values.dig("structuredContent", "users")

      expect(users.pluck("slug")).to contain_exactly(user.slug, former_member.slug)
    end

    it "lists only the most charged merchants, and says when there are more" do
      stub_const("McpService::Tools::ListFilterValues::MERCHANT_LIMIT", 1)
      2.times { create_card_charge("1") }
      create_card_charge("2")

      values = filter_values["structuredContent"]

      expect(values["merchants"].pluck("id")).to eq(["1"])
      expect(values["has_more_merchants"]).to be(true)
    end

    it "refuses organizations the user isn't in" do
      result = filter_values(create(:event).public_id)

      expect(result["isError"]).to be(true)
      expect(result.dig("content", 0, "text")).to include("permission")
    end
  end

  describe "get_transaction" do
    it "returns the transaction" do
      hcb_code = create_transaction

      result = call_tool("get_transaction", { transaction_id: hcb_code.ledger_item.public_id })

      expect(result["isError"]).to be_falsey
      expect(result["structuredContent"]).to include("id" => hcb_code.ledger_item.public_id, "has_receipt" => false, "receipts" => [])
    end

    it "still takes a deprecated HCB code ID, and gives it back as legacy_id" do
      hcb_code = create_transaction

      result = call_tool("get_transaction", { transaction_id: hcb_code.public_id })

      expect(result["isError"]).to be_falsey
      expect(result["structuredContent"]).to include("id" => hcb_code.ledger_item.public_id, "legacy_id" => hcb_code.public_id)
    end

    it "says whether the transaction has a receipt" do
      hcb_code = create_transaction
      upload(call_tool("upload_receipt", { transaction_id: hcb_code.ledger_item.public_id }).dig("structuredContent", "upload_url"))

      result = call_tool("get_transaction", { transaction_id: hcb_code.ledger_item.public_id })

      expect(result["structuredContent"]).to include("has_receipt" => true, "missing_receipt" => false, "receipt_count" => 1)
      expect(result.dig("structuredContent", "receipts").sole).to include("filename" => "receipt.png")
    end

    it "gives a link that downloads each receipt without signing in, until it expires" do
      hcb_code = create_transaction
      upload(call_tool("upload_receipt", { transaction_id: hcb_code.ledger_item.public_id }).dig("structuredContent", "upload_url"))

      freeze_time
      receipt = call_tool("get_transaction", { transaction_id: hcb_code.ledger_item.public_id }).dig("structuredContent", "receipts").sole
      expect(receipt["url_expires_at"]).to eq(1.hour.from_now.iso8601)

      travel 59.minutes
      get receipt["url"]
      expect(response).to have_http_status(:found)
      get response.location
      expect(response).to have_http_status(:ok)
      expect(response.body.b).to eq(file_fixture("receipt.png").binread)

      travel 2.minutes
      get receipt["url"]
      expect(response).to have_http_status(:not_found)

      # Calling the tool again gives a new link
      new_token = create(:api_token, user:, scopes: "mcp")
      get call_tool("get_transaction", { transaction_id: hcb_code.ledger_item.public_id }, token: new_token).dig("structuredContent", "receipts", 0, "url")
      expect(response).to have_http_status(:found)
    end

    it "gives the transaction's author, category and merchant" do
      charge = create(:raw_pending_stripe_transaction).card_charge # Stripe calls the merchant "merchant 1"
      charge.update_columns(merchant_network_id: "UNKNOWN1")
      hcb_code = create_transaction
      TransactionCategoryService.new(model: hcb_code.canonical_transactions.sole).set!(slug: "food-fun")
      hcb_code.ledger_item.update_columns(linked_object_type: "CardCharge", linked_object_id: charge.id, author_id: user.id)

      result = call_tool("get_transaction", { transaction_id: hcb_code.ledger_item.public_id })

      expect(result["structuredContent"]).to include(
        "author"   => { "slug" => user.slug, "name" => user.name },
        "category" => { "slug" => "food-fun", "label" => "Food / fun" },
        "merchant" => { "id" => "UNKNOWN1", "name" => "Merchant 1" }
      )
    end

    it "gives the last four digits of the card a charge was made on" do
      stripe_card = create(:stripe_card, :with_stripe_id, event:, stripe_cardholder: create(:stripe_cardholder), initially_activated: true)
      charge = create(:raw_pending_stripe_transaction).card_charge
      charge.update_columns(stripe_card_id: stripe_card.id)
      hcb_code = create_transaction
      hcb_code.ledger_item.update_columns(linked_object_type: "CardCharge", linked_object_id: charge.id)

      result = call_tool("get_transaction", { transaction_id: hcb_code.ledger_item.public_id })
      expect(result.dig("structuredContent", "card")).to eq("last4" => stripe_card.last4)

      stripe_card.update_columns(initially_activated: false)
      result = call_tool("get_transaction", { transaction_id: hcb_code.ledger_item.public_id })
      expect(result.dig("structuredContent", "card")).to eq("last4" => nil)

      expect(call_tool("get_transaction", { transaction_id: create_transaction.ledger_item.public_id })["structuredContent"]).to include("card" => nil)
    end

    it "refuses a transaction on someone else's organization, whichever ID it's given" do
      hcb_code = create_transaction(event: create(:event))

      [hcb_code.ledger_item.public_id, hcb_code.public_id].each do |transaction_id|
        result = call_tool("get_transaction", { transaction_id: })

        expect(result["isError"]).to be(true)
        expect(result.dig("content", 0, "text")).to include("permission")
      end
    end

    it "reports a missing transaction" do
      %w[lit_doesnotexist txn_doesnotexist].each do |transaction_id|
        result = call_tool("get_transaction", { transaction_id: })

        expect(result["isError"]).to be(true)
        expect(result.dig("content", 0, "text")).to include("Not found")
      end
    end
  end

  describe "list_missing_receipts" do
    # A card authorization as the Stripe webhook imports it (see spec/controllers/api/v4/transactions_controller_spec.rb).
    def create_card_authorization(stripe_card)
      raw_pending_stripe_transaction = create(
        :raw_pending_stripe_transaction, amount_cents: -45_00, date_posted: Date.current,
        stripe_transaction: {
          "card"                 => { "id" => stripe_card.stripe_id },
          "approved"             => true,
          "status"               => "pending",
          "created"              => Time.current.to_i,
          "authorization_method" => "online",
          "merchant_data"        => { "name" => "goBILDA", "category" => "bakeries", "network_id" => "GOBILDA1" }
        }
      )
      cpt = PendingTransactionEngine::CanonicalPendingTransactionService::ImportSingle::Stripe.new(raw_pending_stripe_transaction:).run
      PendingEventMappingEngine::Map::Single::Stripe.new(canonical_pending_transaction: cpt).run
      cpt
    end

    it "lists the user's card charges missing a receipt" do
      stripe_cardholder = user.stripe_cardholder || create(:stripe_cardholder, user:)
      stripe_card = create(:stripe_card, :with_stripe_id, event:, stripe_cardholder:)
      charge = create_card_authorization(stripe_card)
      receipted = create_card_authorization(stripe_card)
      receipt = Receipt.new(receiptable: receipted.ledger_item, user:, upload_method: :api)
      receipt.file.attach(io: File.open(file_fixture("receipt.png")), filename: "receipt.png", content_type: "image/png")
      receipt.save!

      result = call_tool("list_missing_receipts")

      expect(result["isError"]).to be_falsey
      expect(result.dig("structuredContent", "transactions").map { |tx| tx["id"] }).to eq([charge.local_hcb_code.ledger_item.public_id])
      expect(result.dig("structuredContent", "transactions", 0, "missing_receipt")).to be(true)
    end

    it "says who made each charge, where, and how it's categorized" do
      stripe_cardholder = user.stripe_cardholder || create(:stripe_cardholder, user:)
      stripe_card = create(:stripe_card, :with_stripe_id, event:, stripe_cardholder:, initially_activated: true)
      charge = create_card_authorization(stripe_card)

      result = call_tool("list_missing_receipts")

      # Stripe's "bakeries" is in Food / fun, and YellowPages doesn't know goBILDA
      expect(result.dig("structuredContent", "transactions").sole).to include(
        "id"       => charge.local_hcb_code.ledger_item.public_id,
        "author"   => { "slug" => user.slug, "name" => user.name },
        "category" => { "slug" => "food-fun", "label" => "Food / fun" },
        "merchant" => { "id" => "GOBILDA1", "name" => "Go Bilda" },
        "card"     => { "last4" => stripe_card.last4 }
      )
    end
  end

  describe "upload_receipt" do
    def upload_url(transaction_id = nil)
      call_tool("upload_receipt", { transaction_id: }.compact).dig("structuredContent", "upload_url")
    end

    it "attaches a receipt POSTed to its URL to the transaction" do
      hcb_code = create_transaction

      result = call_tool("upload_receipt", { transaction_id: hcb_code.ledger_item.public_id })

      expect(result["isError"]).to be_falsey
      expect(result.dig("structuredContent", "attaches_to", "transaction_id")).to eq(hcb_code.ledger_item.public_id)
      expect(Receipt.count).to eq(0)

      body = upload(result.dig("structuredContent", "upload_url"))

      expect(response).to have_http_status(:created)
      expect(Receipt.sole).to have_attributes(user:, receiptable: hcb_code.ledger_item, upload_method: "mcp")
      expect(Receipt.sole.file.content_type).to eq("image/png")
      expect(body.dig("attached_to", "transaction_id")).to eq(hcb_code.ledger_item.public_id)
      expect(body.dig("receipt", "id")).to eq(Receipt.sole.public_id)
    end

    it "still takes a deprecated HCB code ID, and answers with the ledger item's" do
      hcb_code = create_transaction

      result = call_tool("upload_receipt", { transaction_id: hcb_code.public_id })

      expect(result["isError"]).to be_falsey
      expect(result.dig("structuredContent", "attaches_to", "transaction_id")).to eq(hcb_code.ledger_item.public_id)
    end

    it "takes more than one file on the same URL" do
      hcb_code = create_transaction
      url = upload_url(hcb_code.ledger_item.public_id)

      2.times { upload(url) }

      expect(response).to have_http_status(:created)
      expect(Receipt.where(receiptable: hcb_code.ledger_item).count).to eq(2)
    end

    it "sends a receipt with no transaction to the receipt bin" do
      body = upload(upload_url)

      expect(response).to have_http_status(:created)
      expect(Receipt.sole).to have_attributes(user:, receiptable: nil)
      expect(body["attached_to"]).to eq("receipt_bin")
    end

    it "keeps the URL's token out of the logs" do
      url = upload_url
      logged = nil
      subscriber = ActiveSupport::Notifications.subscribe("start_processing.action_controller") { |event| logged = event.payload }

      upload(url)

      expect(logged[:params]["token"]).to eq("[FILTERED]")
      expect(logged[:path]).to eq("/mcp/receipts?token=[FILTERED]")
    ensure
      ActiveSupport::Notifications.unsubscribe(subscriber)
    end

    it "stops working when the URL expires" do
      url = upload_url

      travel(McpService::ReceiptUpload::EXPIRES_IN + 1.second) { upload(url) }

      expect(response).to have_http_status(:forbidden)
      expect(response.parsed_body["error"]).to include("expired")
      expect(Receipt.count).to eq(0)
    end

    it "stops working when the token is revoked" do
      url = upload_url
      token.revoke

      upload(url)

      expect(response).to have_http_status(:forbidden)
      expect(Receipt.count).to eq(0)
    end

    it "refuses a URL HCB didn't sign" do
      upload("/mcp/receipts?token=#{CGI.escape(Rails.application.message_verifier(:something_else).generate({ "api_token_id" => token.id, "ledger_item_id" => nil }))}")

      expect(response).to have_http_status(:forbidden)
      expect(Receipt.count).to eq(0)
    end

    it "checks again that the user can upload when the file arrives" do
      hcb_code = create_transaction
      url = upload_url(hcb_code.ledger_item.public_id)
      user.organizer_positions.find_by!(event:).update!(role: :reader)

      upload(url)

      expect(response).to have_http_status(:forbidden)
      expect(Receipt.count).to eq(0)
    end

    it "turns away a file over the size limit before parsing it" do
      env = Rack::MockRequest.env_for("/mcp/receipts?token=abc", method: "POST", input: "", "CONTENT_TYPE" => "multipart/form-data; boundary=x")
      env["CONTENT_LENGTH"] = (Receipt::MAX_FILE_SIZE + 2.megabytes).to_s
      parsed = false
      app = ->(_env) { parsed = true; [200, {}, []] }

      status, _headers, body = McpReceiptUploadSizeLimit.new(app).call(env)

      expect(status).to eq(413)
      expect(JSON.parse(body.join)["error"]).to include("too large")
      expect(parsed).to be(false)
      expect(Rails.application.middleware.middlewares.index(McpReceiptUploadSizeLimit)).to be < Rails.application.middleware.middlewares.index(Rack::MethodOverride)
    end

    it "explains how to send the file" do
      post(upload_url, params: { receipt: "receipt.png" })

      expect(response).to have_http_status(:bad_request)
      expect(response.parsed_body["error"]).to include("multipart/form-data", '"file"')
    end

    it "returns the receipt's validation errors" do
      upload(upload_url, Rack::Test::UploadedFile.new(StringIO.new("just some text"), "text/plain", original_filename: "notes.txt"))

      expect(response).to have_http_status(:unprocessable_content)
      expect(response.parsed_body["error"]).to match(/File .*content type/i)
      expect(Receipt.count).to eq(0)
    end

    it "refuses transactions the user can't upload to" do
      other_event = create(:event)
      ct = create(:canonical_transaction, amount_cents: -100)
      create(:canonical_event_mapping, event: other_event, canonical_transaction: ct)
      hcb_code = ct.reload.local_hcb_code

      result = call_tool("upload_receipt", { transaction_id: hcb_code.ledger_item.public_id })

      expect(result["isError"]).to be(true)
      expect(result["structuredContent"]).to be_nil
    end

    it "refuses transactions the user can only read" do
      readable_event = create(:event)
      create(:organizer_position, user:, event: readable_event, role: :reader)
      hcb_code = create_transaction(event: readable_event)

      result = call_tool("upload_receipt", { transaction_id: hcb_code.ledger_item.public_id })

      expect(result["isError"]).to be(true)
      expect(result.dig("content", 0, "text")).to include("permission")
    end
  end

  describe "upload_receipt_from_url" do
    let(:file_url) { "https://files.example.com/receipt.png" }

    before { allow(Resolv).to receive(:getaddresses).and_call_original }

    # Serves a file at `url` for upload_receipt_from_url to download. SsrfFilter looks up
    # the host itself before connecting, so that answers with a public address.
    def stub_file(url = "https://files.example.com/receipt.png", body: file_fixture("receipt.png").binread, content_type: "image/png", headers: {})
      allow(Resolv).to receive(:getaddresses).with(URI(url).host).and_return(["93.184.215.14"])
      stub_request(:get, url).to_return(body:, headers: { "Content-Type" => content_type }.merge(headers))
    end

    def upload_receipt(file_url: self.file_url, **arguments)
      call_tool("upload_receipt_from_url", { file_url:, **arguments })
    end

    def error_text(result)
      expect(result["isError"]).to be(true)
      result.dig("content", 0, "text")
    end

    it "downloads the file and attaches it to the transaction" do
      hcb_code = create_transaction
      stub_file
      expect(Net::HTTP).to receive(:start).with("files.example.com", 443, hash_including(ipaddr: "93.184.215.14", ignore_eof: false)).and_call_original

      result = upload_receipt(transaction_id: hcb_code.ledger_item.public_id)

      expect(result["isError"]).to be_falsey
      expect(Receipt.sole).to have_attributes(user:, receiptable: hcb_code.ledger_item, upload_method: "mcp")
      expect(Receipt.sole.file.blob).to have_attributes(filename: "receipt.png", content_type: "image/png", byte_size: file_fixture("receipt.png").size)
      expect(result.dig("structuredContent", "attached_to", "transaction_id")).to eq(hcb_code.ledger_item.public_id)
      expect(result.dig("structuredContent", "receipt", "id")).to eq(Receipt.sole.public_id)
    end

    it "sends a receipt with no transaction to the receipt bin" do
      stub_file

      result = upload_receipt

      expect(Receipt.sole).to have_attributes(user:, receiptable: nil)
      expect(result.dig("structuredContent", "attached_to")).to eq("receipt_bin")
    end

    it "follows redirects and takes the file's name from Content-Disposition" do
      stub_request(:get, file_url).to_return(status: 302, body: "Redirecting", headers: { "Location" => "https://cdn.example.com/f/abc123?signature=xyz" })
      stub_file("https://cdn.example.com/f/abc123?signature=xyz", headers: { "Content-Disposition" => "attachment; filename*=UTF-8''caf%C3%A9%20receipt.png" })
      allow(Resolv).to receive(:getaddresses).with("files.example.com").and_return(["93.184.215.14"])

      upload_receipt

      expect(Receipt.sole.file.blob).to have_attributes(filename: "café receipt.png", byte_size: file_fixture("receipt.png").size)
    end

    it "takes names that aren't valid UTF-8 or that hold a null byte" do
      allow(Resolv).to receive(:getaddresses).with("files.example.com").and_return(["93.184.215.14"])
      stub_request(:get, /files\.example\.com/).to_return(body: file_fixture("receipt.png").binread, headers: { "Content-Type" => "image/png" })

      upload_receipt(file_url: "https://files.example.com/caf%E9%00.png")

      expect(Receipt.sole.file.filename.to_s).to end_with(".png")
    end

    it "keeps UTF-8 in a quoted Content-Disposition name" do
      stub_file(headers: { "Content-Disposition" => %(attachment; filename="café reçu.png").b })

      upload_receipt

      expect(Receipt.sole.file.filename.to_s).to eq("café reçu.png")
    end

    it "explains a redirect to a link that isn't valid" do
      allow(Resolv).to receive(:getaddresses).with("files.example.com").and_return(["93.184.215.14"])
      stub_request(:get, file_url).to_return(status: 302, headers: { "Location" => "https://cdn.example.com/my receipt.png" })

      expect(error_text(upload_receipt)).to include("isn't valid")
    end

    it "names a file from a link without an extension by its contents" do
      stub_file("https://files.example.com/download?id=1", content_type: "application/octet-stream")

      upload_receipt(file_url: "https://files.example.com/download?id=1")

      expect(Receipt.sole.file.blob).to have_attributes(filename: "download.png", content_type: "image/png")
    end

    it "refuses private addresses" do
      ["http://127.0.0.1/receipt.png", "http://169.254.169.254/latest/meta-data/", "http://[::1]/receipt.png", "http://10.0.0.5:3000/receipt.png"].each do |url|
        expect(error_text(upload_receipt(file_url: url))).to include("public addresses"), url
      end
      expect(Receipt.count).to eq(0)
    end

    it "refuses a redirect to a private address" do
      allow(Resolv).to receive(:getaddresses).with("files.example.com").and_return(["93.184.215.14"])
      stub_request(:get, file_url).to_return(status: 302, headers: { "Location" => "http://169.254.169.254/latest/meta-data/" })

      expect(error_text(upload_receipt)).to include("public addresses")
      expect(a_request(:get, /169\.254\.169\.254/)).not_to have_been_made
    end

    it "refuses a host that resolves to a private address" do
      allow(Resolv).to receive(:getaddresses).with("internal.example.com").and_return(["10.1.2.3"])

      expect(error_text(upload_receipt(file_url: "https://internal.example.com/receipt.png"))).to include("public addresses")
    end

    it "refuses links that aren't http or https" do
      ["file:///etc/passwd", "ftp://files.example.com/receipt.png", "receipt.png", "not a link"].each do |url|
        expect(error_text(upload_receipt(file_url: url))).to match(/http or https|valid link/), url
      end
    end

    it "explains a link to a web page instead of a file" do
      stub_file(body: "<!DOCTYPE html><html><body>Sign in to view this file</body></html>", content_type: "text/html; charset=utf-8")

      expect(error_text(upload_receipt)).to include("web page")
      expect(Receipt.count).to eq(0)
    end

    it "explains a download that fails" do
      allow(Resolv).to receive(:getaddresses).with("files.example.com").and_return(["93.184.215.14"])
      stub_request(:get, file_url).to_return(status: 403, body: "Forbidden")

      expect(error_text(upload_receipt)).to include("HTTP 403")
    end

    it "gives up on a download that takes too long" do
      allow(Resolv).to receive(:getaddresses).with("files.example.com").and_return(["93.184.215.14"])
      stub_request(:get, file_url).to_timeout

      expect(error_text(upload_receipt)).to include("too long")
    end

    it "gives up on a download that runs past the deadline" do
      stub_const("McpService::ReceiptDownload::DEADLINE", 0.1)
      allow(Resolv).to receive(:getaddresses).with("files.example.com").and_return(["93.184.215.14"])
      stub_request(:get, file_url).to_return { sleep 1 }

      expect(error_text(upload_receipt)).to include("too long")
    end

    it "doesn't repeat what a server that isn't speaking HTTP sent" do
      allow(Resolv).to receive(:getaddresses).with("files.example.com").and_return(["93.184.215.14"])
      stub_request(:get, file_url).to_raise(Net::HTTPBadResponse.new('wrong status line: "SSH-2.0-OpenSSH_9.6"'))

      message = error_text(upload_receipt)

      expect(message).to include("couldn't download")
      expect(message).not_to include("SSH")
    end

    it "stops downloading a file over the size limit" do
      stub_const("Receipt::MAX_FILE_SIZE", 100.bytes)
      stub_file

      expect(error_text(upload_receipt)).to include("too large")
      expect(Receipt.count).to eq(0)
    end

    it "turns away a file that says it's over the size limit" do
      stub_file(headers: { "Content-Length" => (Receipt::MAX_FILE_SIZE + 1).to_s })

      expect(error_text(upload_receipt)).to include("too large")
    end

    it "returns the receipt's validation errors" do
      stub_file("https://files.example.com/notes.txt", body: "just some text", content_type: "text/plain")

      expect(error_text(upload_receipt(file_url: "https://files.example.com/notes.txt"))).to match(/File .*content type/i)
      expect(Receipt.count).to eq(0)
    end

    it "keeps file_url and attached files' download links out of the logs" do
      stub_file
      logged = nil
      subscriber = ActiveSupport::Notifications.subscribe("start_processing.action_controller") { |event| logged = event.payload }

      upload_receipt

      expect(logged[:params].to_s).not_to include("files.example.com")
      expect(logged[:params].dig("params", "arguments", "file_url")).to eq("[FILTERED]")

      call_tool("upload_receipt_from_url", { file: { download_url: file_url, file_id: "file_abc123", file_name: "" } })

      expect(Receipt.last.file.filename.to_s).to eq("receipt.png")
      expect(logged[:params].to_s).not_to include("files.example.com")
    ensure
      ActiveSupport::Notifications.unsubscribe(subscriber)
    end

    it "limits how many links a user can have downloaded in a minute" do
      allow(Rails).to receive(:cache).and_return(ActiveSupport::Cache::MemoryStore.new)
      stub_const("McpService::Tools::UploadReceiptFromUrl::DOWNLOADS_PER_MINUTE", 1)
      stub_file

      upload_receipt

      expect(error_text(upload_receipt)).to include("too quickly")
      expect(a_request(:get, file_url)).to have_been_made.once
    end

    it "turns a download away while the web server's download slots are taken" do
      stub_file
      taken = McpService::ReceiptDownload::SLOTS.drain_permits

      expect(error_text(upload_receipt)).to include("busy")
      expect(a_request(:get, file_url)).not_to have_been_made
    ensure
      McpService::ReceiptDownload::SLOTS.release(taken)
    end

    it "marks file as a file ChatGPT fills in from an attachment" do
      tool = mcp("tools/list").dig("result", "tools").find { |t| t["name"] == "upload_receipt_from_url" }

      expect(tool.dig("_meta", "openai/fileParams")).to eq(["file"])
      expect(tool.dig("inputSchema", "properties", "file", "properties").keys).to contain_exactly("download_url", "file_id", "mime_type", "file_name")
      expect(tool.dig("inputSchema", "properties", "file", "required")).to contain_exactly("download_url", "file_id")
      expect(tool.dig("inputSchema", "required")).to be_blank
    end

    it "downloads a file attached in ChatGPT, named by its file_name" do
      hcb_code = create_transaction
      url = "https://files.oaiusercontent.com/file-abc123?se=2026-12-16&sig=xyz"
      stub_file(url, content_type: "application/octet-stream")

      result = call_tool("upload_receipt_from_url", { transaction_id: hcb_code.ledger_item.public_id, file: { download_url: url, file_id: "file_abc123", mime_type: "image/png", file_name: "lunch receipt.png" } })

      expect(result["isError"]).to be_falsey
      expect(Receipt.sole).to have_attributes(receiptable: hcb_code.ledger_item, upload_method: "mcp")
      expect(Receipt.sole.file.blob).to have_attributes(filename: "lunch receipt.png", content_type: "image/png")
    end

    it "asks for a link or a file when given neither" do
      expect(error_text(call_tool("upload_receipt_from_url", {}))).to include("file_url")
    end

    it "refuses transactions the user can't upload to, without downloading the file" do
      other_event = create(:event)
      ct = create(:canonical_transaction, amount_cents: -100)
      create(:canonical_event_mapping, event: other_event, canonical_transaction: ct)
      hcb_code = ct.reload.local_hcb_code
      stub_file

      result = upload_receipt(transaction_id: hcb_code.ledger_item.public_id)

      expect(result["isError"]).to be(true)
      expect(result["structuredContent"]).to be_nil
      expect(a_request(:get, file_url)).not_to have_been_made
    end

    it "refuses transactions the user can only read" do
      readable_event = create(:event)
      create(:organizer_position, user:, event: readable_event, role: :reader)
      hcb_code = create_transaction(event: readable_event)
      stub_file

      expect(error_text(upload_receipt(transaction_id: hcb_code.ledger_item.public_id))).to include("permission")
      expect(a_request(:get, file_url)).not_to have_been_made
    end
  end
end
