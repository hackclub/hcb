# frozen_string_literal: true

require "rails_helper"

RSpec.describe "MCP server", type: :request do
  let(:user) { create(:user) }
  let(:event) { create(:event, name: "Hack Club HQ") }
  let(:token) { create(:api_token, user:, scopes: "mcp") }

  before { create(:organizer_position, user:, event:) }

  def mcp(method, params = {}, token: self.token)
    headers = { "Content-Type" => "application/json", "Accept" => "application/json, text/event-stream" }
    headers["Authorization"] = "Bearer #{token.token}" if token
    post("/mcp", params: { jsonrpc: "2.0", id: 1, method:, params: }.to_json, headers:)
    response.parsed_body
  end

  def call_tool(name, arguments = {}, **options)
    mcp("tools/call", { name:, arguments: }, **options)["result"]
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
    get "/api/v4/user", headers: { "Authorization" => "Bearer #{token.token}" }

    expect(response).to have_http_status(:unauthorized)
  end

  it "initializes" do
    body = mcp("initialize", { protocolVersion: "2025-06-18", capabilities: {}, clientInfo: { name: "rspec", version: "1.0" } })

    expect(response).to have_http_status(:ok)
    expect(body.dig("result", "serverInfo", "name")).to eq("hcb")
  end

  it "lists the tools" do
    names = mcp("tools/list").dig("result", "tools").map { |tool| tool["name"] }

    expect(names).to contain_exactly("list_organizations", "list_transactions", "get_transaction", "list_missing_receipts", "upload_receipt", "send_transfer")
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

  describe "list_transactions" do
    it "lists the organization's transactions" do
      hcb_code = create_transaction(memo: "Pizza for the hackathon")

      result = call_tool("list_transactions", { organization_id: event.public_id })

      expect(result["isError"]).to be_falsey
      expect(result.dig("structuredContent", "transactions")).to contain_exactly(
        hash_including("id" => hcb_code.public_id, "amount_cents" => -1234, "memo" => "PIZZA FOR THE HACKATHON")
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

      expect(result.dig("structuredContent", "transactions").map { |tx| tx["id"] }).to eq([recent.public_id])
    end

    it "lists transactions from all of the user's organizations without organization_id" do
      other_event = create(:event)
      create(:organizer_position, user:, event: other_event, role: :reader)
      ours = [create_transaction, create_transaction(event: other_event)]
      create_transaction(event: create(:event)) # not a member

      result = call_tool("list_transactions")

      expect(result["isError"]).to be_falsey
      expect(result.dig("structuredContent", "transactions").map { |tx| tx["id"] }).to match_array(ours.map(&:public_id))
      expect(result["structuredContent"]).not_to have_key("organization")
    end

    it "finds every transaction missing a receipt" do
      missing = create_transaction
      missing.ledger_item.update_columns(receipt_required: true)
      receipted = create_transaction
      receipted.ledger_item.update_columns(receipt_required: true, receipt_count: 1)
      create_transaction.ledger_item.update_columns(receipt_required: false)

      result = call_tool("list_transactions", { query: { receipt_required: true, receipt_count: 0, marked_no_or_lost_receipt_at: nil } })

      expect(result.dig("structuredContent", "transactions").map { |tx| tx["id"] }).to eq([missing.public_id])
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
  end

  describe "get_transaction" do
    it "returns the transaction" do
      hcb_code = create_transaction

      result = call_tool("get_transaction", { transaction_id: hcb_code.public_id })

      expect(result["isError"]).to be_falsey
      expect(result["structuredContent"]).to include("id" => hcb_code.public_id, "has_receipt" => false, "receipts" => [])
    end

    it "says whether the transaction has a receipt" do
      hcb_code = create_transaction
      call_tool("upload_receipt", { transaction_id: hcb_code.public_id, filename: "receipt.png", file_base64: Base64.strict_encode64(file_fixture("receipt.png").binread) })

      result = call_tool("get_transaction", { transaction_id: hcb_code.public_id })

      expect(result["structuredContent"]).to include("has_receipt" => true, "missing_receipt" => false, "receipt_count" => 1)
      expect(result.dig("structuredContent", "receipts").sole).to include("filename" => "receipt.png")
    end

    it "reports a missing transaction" do
      result = call_tool("get_transaction", { transaction_id: "txn_doesnotexist" })

      expect(result["isError"]).to be(true)
      expect(result.dig("content", 0, "text")).to include("Not found")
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
          "merchant_data"        => { "name" => "goBILDA", "category" => "bakeries" }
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
      expect(result.dig("structuredContent", "transactions").map { |tx| tx["id"] }).to eq([charge.local_hcb_code.public_id])
      expect(result.dig("structuredContent", "transactions", 0, "missing_receipt")).to be(true)
    end
  end

  describe "upload_receipt" do
    let(:file_base64) { Base64.strict_encode64(file_fixture("receipt.png").binread) }

    it "attaches the receipt to the transaction" do
      hcb_code = create_transaction

      result = call_tool("upload_receipt", { transaction_id: hcb_code.public_id, filename: "receipt.png", file_base64: })

      expect(result["isError"]).to be_falsey
      expect(Receipt.sole).to have_attributes(user:, receiptable: hcb_code.ledger_item, upload_method: "api")
      expect(Receipt.sole.file.content_type).to eq("image/png")
      expect(result.dig("structuredContent", "attached_to", "transaction_id")).to eq(hcb_code.public_id)
    end

    it "sends a receipt with no transaction to the receipt bin" do
      result = call_tool("upload_receipt", { filename: "receipt.png", file_base64: "data:image/png;base64,#{file_base64}" })

      expect(result["isError"]).to be_falsey
      expect(Receipt.sole).to have_attributes(user:, receiptable: nil)
      expect(result.dig("structuredContent", "attached_to")).to eq("receipt_bin")
    end

    it "rejects invalid base64" do
      result = call_tool("upload_receipt", { filename: "receipt.png", file_base64: "not base64!" })

      expect(result["isError"]).to be(true)
      expect(Receipt.count).to eq(0)
    end

    it "returns the receipt's validation errors" do
      result = call_tool("upload_receipt", { filename: "notes.txt", file_base64: Base64.strict_encode64("just some text") })

      expect(result["isError"]).to be(true)
      expect(result.dig("content", 0, "text")).to match(/File .*content type/i)
      expect(Receipt.count).to eq(0)
    end

    it "refuses transactions the user can't upload to" do
      other_event = create(:event)
      ct = create(:canonical_transaction, amount_cents: -100)
      create(:canonical_event_mapping, event: other_event, canonical_transaction: ct)
      hcb_code = ct.reload.local_hcb_code

      result = call_tool("upload_receipt", { transaction_id: hcb_code.public_id, filename: "receipt.png", file_base64: })

      expect(result["isError"]).to be(true)
      expect(Receipt.count).to eq(0)
    end
  end

  describe "send_transfer" do
    let(:source_event) { create(:event, :with_positive_balance, name: "Hack Club Bank") }

    before { create(:organizer_position, user:, event: source_event) }

    it "sends a transfer between the user's organizations" do
      result = call_tool("send_transfer", { from_organization_id: source_event.public_id, to_organization_id: event.slug, amount_cents: 25_00, memo: "Pizza for the hackathon" })

      expect(result["isError"]).to be_falsey
      disbursement = Disbursement.sole
      expect(disbursement).to have_attributes(source_event:, destination_event: event, amount: 25_00, name: "Pizza for the hackathon", transfer_type: "transfer", requested_by: user, aasm_state: "reviewing")
      expect(disbursement.source_transaction_category.slug).to eq("internal-transfer")
      expect(result.dig("structuredContent", "transfer")).to include(
        "id"                => disbursement.public_id,
        "status"            => "pending",
        "amount_cents"      => 25_00,
        "from_organization" => hash_including("id" => source_event.public_id),
        "to_organization"   => hash_including("id" => event.public_id),
        "transaction_id"    => disbursement.local_hcb_code.public_id
      )
    end

    it "explains when the organization doesn't have enough money" do
      result = call_tool("send_transfer", { from_organization_id: event.public_id, to_organization_id: source_event.public_id, amount_cents: 25_00, memo: "Too much" })

      expect(result["isError"]).to be(true)
      expect(result.dig("content", 0, "text")).to include("enough money")
      expect(Disbursement.count).to eq(0)
    end

    it "doesn't let admins skip review or the balance check" do
      user.update!(access_level: :admin)

      result = call_tool("send_transfer", { from_organization_id: event.public_id, to_organization_id: source_event.public_id, amount_cents: 25_00, memo: "Admin" })

      expect(result["isError"]).to be(true)
      expect(result.dig("content", 0, "text")).to include("enough money")
    end

    it "refuses to send from organizations the user doesn't manage" do
      other_event = create(:event, :with_positive_balance)
      create(:organizer_position, user:, event: other_event, role: :member)

      result = call_tool("send_transfer", { from_organization_id: other_event.public_id, to_organization_id: event.public_id, amount_cents: 1_00, memo: "Nope" })

      expect(result["isError"]).to be(true)
      expect(result.dig("content", 0, "text")).to include("permission")
      expect(Disbursement.count).to eq(0)
    end

    it "refuses to send to private organizations the user isn't in" do
      private_event = create(:event, is_public: false)

      result = call_tool("send_transfer", { from_organization_id: source_event.public_id, to_organization_id: private_event.public_id, amount_cents: 1_00, memo: "Nope" })

      expect(result["isError"]).to be(true)
      expect(result.dig("content", 0, "text")).to include("permission")
    end

    it "reports a missing organization" do
      result = call_tool("send_transfer", { from_organization_id: source_event.public_id, to_organization_id: "org_doesnotexist", amount_cents: 1_00, memo: "Nope" })

      expect(result["isError"]).to be(true)
      expect(result.dig("content", 0, "text")).to include("Not found")
    end

    it "rejects a memo that's too long or a non-positive amount" do
      result = call_tool("send_transfer", { from_organization_id: source_event.public_id, to_organization_id: event.public_id, amount_cents: 0, memo: "Zero" })
      expect(result["isError"]).to be(true)
      expect(result.dig("content", 0, "text")).to include("amount_cents")

      result = call_tool("send_transfer", { from_organization_id: source_event.public_id, to_organization_id: event.public_id, amount_cents: 1_00, memo: "x" * 61 })
      expect(result["isError"]).to be(true)
      expect(result.dig("content", 0, "text")).to include("memo")

      expect(Disbursement.count).to eq(0)
    end
  end
end
