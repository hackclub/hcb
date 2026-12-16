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

    expect(names).to contain_exactly("list_organizations", "list_transactions", "get_transaction", "list_missing_receipts", "prepare_receipt_upload", "upload_receipt")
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
      expect(Receipt.sole).to have_attributes(user:, receiptable: hcb_code.ledger_item, upload_method: "mcp")
      expect(Receipt.sole.file.content_type).to eq("image/png")
      expect(result.dig("structuredContent", "attached_to", "transaction_id")).to eq(hcb_code.public_id)
    end

    it "keeps the file out of the logs" do
      logged_params = nil
      subscriber = ActiveSupport::Notifications.subscribe("start_processing.action_controller") { |event| logged_params = event.payload[:params] }

      call_tool("upload_receipt", { filename: "receipt.png", file_base64: })

      expect(logged_params.dig("params", "arguments", "file_base64")).to eq("[FILTERED]")
      expect(logged_params.dig("params", "arguments", "filename")).to eq("receipt.png")
    ensure
      ActiveSupport::Notifications.unsubscribe(subscriber)
    end

    it "sends a receipt with no transaction to the receipt bin" do
      result = call_tool("upload_receipt", { filename: "receipt.png", file_base64: "data:image/png;base64,#{file_base64}" })

      expect(result["isError"]).to be_falsey
      expect(Receipt.sole).to have_attributes(user:, receiptable: nil)
      expect(result.dig("structuredContent", "attached_to")).to eq("receipt_bin")
    end

    it "takes files over the transport's default 4 MiB cap" do
      large_file = file_fixture("receipt.png").binread + ("\0" * 5.megabytes)

      result = call_tool("upload_receipt", { filename: "receipt.png", file_base64: Base64.strict_encode64(large_file) })

      expect(result["isError"]).to be_falsey
      expect(Receipt.sole.file.byte_size).to eq(large_file.bytesize)
    end

    it "lets a receipt at HCB's size limit through the transport" do
      expect(McpController::MAX_REQUEST_BYTES).to be > (Receipt::MAX_FILE_SIZE * 4 / 3)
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

  describe "upload links" do
    let(:png) { file_fixture("receipt.png").binread }

    def prepare(filename = "receipt.png", **)
      call_tool("prepare_receipt_upload", { filename: }, **)["structuredContent"]
    end

    def upload(url, body = png, **)
      put(url, params: body, headers: { "Content-Type" => "application/octet-stream" }, **)
      response.parsed_body
    end

    it "uploads through a link and attaches the receipt" do
      hcb_code = create_transaction
      prepared = prepare("costco receipt.png")
      expect(prepared).to include("method" => "PUT")
      expect(prepared["curl_example"]).to eq(%(curl -sS -T costco\\ receipt.png "#{prepared["upload_url"]}"))

      uploaded = upload(prepared["upload_url"])
      expect(response).to have_http_status(:created)
      expect(uploaded).to include("filename" => "costco receipt.png", "byte_size" => png.bytesize)

      result = call_tool("upload_receipt", { transaction_id: hcb_code.public_id, upload_id: uploaded["upload_id"] })

      expect(result["isError"]).to be_falsey
      expect(Receipt.sole).to have_attributes(user:, receiptable: hcb_code.ledger_item, upload_method: "mcp")
      expect(Receipt.sole.file.filename.to_s).to eq("costco receipt.png")
      expect(Receipt.sole.file.content_type).to eq("image/png")
    end

    it "takes the file whatever its Content-Type says" do
      ["application/json", "image/png", nil].each do |content_type|
        put prepare["upload_url"], params: png, headers: { "Content-Type" => content_type }.compact

        expect(response).to have_http_status(:created), content_type.inspect
      end
    end

    it "keeps the file out of the logs" do
      logged_params = nil
      subscriber = ActiveSupport::Notifications.subscribe("start_processing.action_controller") { |event| logged_params = event.payload[:params] }

      upload(prepare["upload_url"])

      expect(logged_params.to_s).not_to include("PNG")
    ensure
      ActiveSupport::Notifications.unsubscribe(subscriber)
    end

    it "sends a receipt with no transaction to the receipt bin" do
      upload_id = upload(prepare["upload_url"])["upload_id"]

      call_tool("upload_receipt", { upload_id: })

      expect(Receipt.sole).to have_attributes(user:, receiptable: nil)
    end

    it "only uses each upload once" do
      upload_id = upload(prepare["upload_url"])["upload_id"]
      call_tool("upload_receipt", { upload_id: })

      result = call_tool("upload_receipt", { upload_id: })

      expect(result["isError"]).to be(true)
      expect(result.dig("content", 0, "text")).to include("already been used")
      expect(Receipt.count).to eq(1)
    end

    it "only uses each upload once when two calls race for it" do
      upload_id = upload(prepare["upload_url"])["upload_id"]

      # The other call wins: it makes its receipt just before this one gets the lock.
      allow_any_instance_of(ActiveStorage::Blob).to receive(:with_lock).and_wrap_original do |original, *args, &block|
        Receipt.create!(file: original.receiver, user:, upload_method: :mcp) unless Receipt.exists?
        original.call(*args, &block)
      end

      result = call_tool("upload_receipt", { upload_id: })

      expect(result["isError"]).to be(true)
      expect(result.dig("content", 0, "text")).to include("already been used")
      expect(Receipt.count).to eq(1)
    end

    it "doesn't let another user attach someone's upload" do
      upload_id = upload(prepare["upload_url"])["upload_id"]
      other_user = create(:user)

      result = call_tool("upload_receipt", { upload_id: }, token: create(:api_token, user: other_user, scopes: "mcp"))

      expect(result["isError"]).to be(true)
      expect(Receipt.count).to eq(0)
    end

    it "refuses tampered and expired links" do
      upload("/mcp/uploads/not-a-real-link")
      expect(response).to have_http_status(:not_found)

      url = prepare["upload_url"]
      travel(McpService::ReceiptUpload::LINK_EXPIRY + 1.second) { upload(url) }
      expect(response).to have_http_status(:not_found)
    end

    it "stops taking uploads once the assistant is disconnected" do
      url = prepare["upload_url"]
      token.revoke

      upload(url)

      expect(response).to have_http_status(:forbidden)
      expect(ActiveStorage::Blob.count).to eq(0)
    end

    it "refuses files a receipt can't be" do
      upload(prepare("notes.txt")["upload_url"], "just some text")

      expect(response).to have_http_status(:unprocessable_content)
      expect(response.parsed_body["error"]).to include("image, a PDF, or a CSV")
      expect(ActiveStorage::Blob.count).to eq(0)
    end

    it "refuses files over HCB's size limit before reading them" do
      allow(Receipt).to receive(:const_get).and_call_original
      stub_const("Receipt::MAX_FILE_SIZE", png.bytesize - 1)

      upload(prepare["upload_url"])

      expect(response).to have_http_status(:content_too_large)
      expect(ActiveStorage::Blob.count).to eq(0)
    end

    it "refuses an expired upload_id" do
      upload_id = upload(prepare["upload_url"])["upload_id"]

      travel McpService::ReceiptUpload::UPLOAD_ID_EXPIRY + 1.second
      result = call_tool("upload_receipt", { upload_id: }, token: create(:api_token, user:, scopes: "mcp"))

      expect(result["isError"]).to be(true)
      expect(result.dig("content", 0, "text")).to include("invalid or has expired")
    end

    it "deletes uploads that never became a receipt" do
      upload_id = upload(prepare["upload_url"])["upload_id"]
      blob = ActiveStorage::Blob.sole
      expect(McpService::PurgeUnclaimedUploadJob).to have_been_enqueued.with(blob)

      McpService::PurgeUnclaimedUploadJob.perform_now(blob)

      expect(ActiveStorage::Blob.count).to eq(0)
      expect(call_tool("upload_receipt", { upload_id: })["isError"]).to be(true)
    end

    it "keeps uploads that became a receipt" do
      call_tool("upload_receipt", { upload_id: upload(prepare["upload_url"])["upload_id"] })

      McpService::PurgeUnclaimedUploadJob.perform_now(ActiveStorage::Blob.sole)

      expect(Receipt.sole.file).to be_attached
    end

    it "asks for one file source" do
      expect(call_tool("upload_receipt", {}).dig("content", 0, "text")).to include("Pass upload_id")
      expect(call_tool("upload_receipt", { upload_id: "x", file_base64: "eA==" }).dig("content", 0, "text")).to include("not both")
      expect(call_tool("upload_receipt", { file_base64: "eA==" }).dig("content", 0, "text")).to include("filename is required")
    end
  end
end
