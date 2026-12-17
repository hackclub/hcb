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

    expect(names).to contain_exactly("list_organizations", "list_transactions", "get_transaction", "list_missing_receipts", "upload_receipt", "upload_receipt_from_url", "send_transfer")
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

    # MCP tokens never carry the admin scopes, so an admin is a regular user here.
    it "refuses an admin organizations they aren't in" do
      admin = create(:user, :make_admin)
      token = create(:api_token, user: admin, scopes: "mcp")

      result = call_tool("list_transactions", { organization_id: create(:event).public_id }, token:)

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
      upload(call_tool("upload_receipt", { transaction_id: hcb_code.public_id }).dig("structuredContent", "upload_url"))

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
    def upload_url(transaction_id = nil)
      call_tool("upload_receipt", { transaction_id: }.compact).dig("structuredContent", "upload_url")
    end

    it "attaches a receipt POSTed to its URL to the transaction" do
      hcb_code = create_transaction

      result = call_tool("upload_receipt", { transaction_id: hcb_code.public_id })

      expect(result["isError"]).to be_falsey
      expect(result.dig("structuredContent", "attaches_to", "transaction_id")).to eq(hcb_code.public_id)
      expect(Receipt.count).to eq(0)

      body = upload(result.dig("structuredContent", "upload_url"))

      expect(response).to have_http_status(:created)
      expect(Receipt.sole).to have_attributes(user:, receiptable: hcb_code.ledger_item, upload_method: "mcp")
      expect(Receipt.sole.file.content_type).to eq("image/png")
      expect(body.dig("attached_to", "transaction_id")).to eq(hcb_code.public_id)
      expect(body.dig("receipt", "id")).to eq(Receipt.sole.public_id)
    end

    it "takes more than one file on the same URL" do
      hcb_code = create_transaction
      url = upload_url(hcb_code.public_id)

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
      url = upload_url(hcb_code.public_id)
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

      result = call_tool("upload_receipt", { transaction_id: hcb_code.public_id })

      expect(result["isError"]).to be(true)
      expect(result["structuredContent"]).to be_nil
    end

    it "refuses transactions the user can only read" do
      readable_event = create(:event)
      create(:organizer_position, user:, event: readable_event, role: :reader)
      hcb_code = create_transaction(event: readable_event)

      result = call_tool("upload_receipt", { transaction_id: hcb_code.public_id })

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

      result = upload_receipt(transaction_id: hcb_code.public_id)

      expect(result["isError"]).to be_falsey
      expect(Receipt.sole).to have_attributes(user:, receiptable: hcb_code.ledger_item, upload_method: "mcp")
      expect(Receipt.sole.file.blob).to have_attributes(filename: "receipt.png", content_type: "image/png", byte_size: file_fixture("receipt.png").size)
      expect(result.dig("structuredContent", "attached_to", "transaction_id")).to eq(hcb_code.public_id)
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

    it "keeps file_url out of the logs" do
      stub_file
      logged = nil
      subscriber = ActiveSupport::Notifications.subscribe("start_processing.action_controller") { |event| logged = event.payload }

      upload_receipt

      expect(logged[:params].to_s).not_to include("files.example.com")
      expect(logged[:params].dig("params", "arguments", "file_url")).to eq("[FILTERED]")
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

    it "refuses transactions the user can't upload to, without downloading the file" do
      other_event = create(:event)
      ct = create(:canonical_transaction, amount_cents: -100)
      create(:canonical_event_mapping, event: other_event, canonical_transaction: ct)
      hcb_code = ct.reload.local_hcb_code
      stub_file

      result = upload_receipt(transaction_id: hcb_code.public_id)

      expect(result["isError"]).to be(true)
      expect(result["structuredContent"]).to be_nil
      expect(a_request(:get, file_url)).not_to have_been_made
    end

    it "refuses transactions the user can only read" do
      readable_event = create(:event)
      create(:organizer_position, user:, event: readable_event, role: :reader)
      hcb_code = create_transaction(event: readable_event)
      stub_file

      expect(error_text(upload_receipt(transaction_id: hcb_code.public_id))).to include("permission")
      expect(a_request(:get, file_url)).not_to have_been_made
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
