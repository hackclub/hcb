# frozen_string_literal: true

require "rails_helper"
require "base64"
require "digest"

RSpec.describe "MCP file uploads (io.modelcontextprotocol/files)", type: :request do
  let_it_be(:user) { create(:user) }
  let_it_be(:event) { create(:event, name: "Hack Club HQ") }
  let(:token) { create(:api_token, user:, scopes: "mcp", expires_in: 1.hour) }
  let(:receipt_bytes) { file_fixture("receipt.png").binread }
  let(:receipt_digest) { Base64.urlsafe_encode64(Digest::SHA256.digest(receipt_bytes), padding: false) }

  before_all { create(:organizer_position, user:, event:) }

  def modern_meta(extensions: { "io.modelcontextprotocol/files" => { upload: {} } })
    {
      "io.modelcontextprotocol/protocolVersion"    => "2026-07-28",
      "io.modelcontextprotocol/clientCapabilities" => { extensions: }
    }
  end

  def mcp(method, params = {}, token: self.token, meta: modern_meta)
    full_params = meta ? params.merge(_meta: meta) : params
    headers = { "Content-Type" => "application/json", "Accept" => "application/json, text/event-stream" }
    headers["Authorization"] = "Bearer #{token.plaintext_token}" if token
    if meta
      headers["MCP-Protocol-Version"] = meta["io.modelcontextprotocol/protocolVersion"]
      headers["Mcp-Method"] = method
      headers["Mcp-Name"] = params[:name] if method == "tools/call" && params[:name]
    end
    post("/mcp", params: { jsonrpc: "2.0", id: 1, method:, params: full_params }.to_json, headers:)
    response.parsed_body
  end

  def call_tool(name, arguments = {}, request_state: nil, **options)
    params = { name:, arguments: }
    params[:requestState] = request_state unless request_state.nil?
    mcp("tools/call", params, **options)
  end

  def stage_put(target, bytes = receipt_bytes)
    put(target["url"], params: bytes, headers: target["headers"])
  end

  def create_transaction(event: self.event)
    ct = create(:canonical_transaction, amount_cents: -1234, memo: "Test transaction", date: Date.current)
    create(:canonical_event_mapping, event:, canonical_transaction: ct)
    hcb_code = ct.reload.local_hcb_code
    Ledger::Mapping.map_primary!(ledger: event.ledger, ledger_item: hcb_code.ledger_item, mapped_by: Ledger::Mapper::SYSTEM)
    hcb_code
  end

  def file_input(overrides = {})
    { id: "file-1", name: "receipt.png", mimeType: "image/png", size: receipt_bytes.bytesize }.merge(overrides)
  end

  describe "discovery and tool negotiation" do
    it "advertises io.modelcontextprotocol/files in server/discover" do
      body = mcp("server/discover", {}, meta: nil)

      expect(response).to have_http_status(:ok)
      expect(body.dig("result", "capabilities", "extensions", "io.modelcontextprotocol/files")).to eq("upload" => {})
    end

    it "serves the x-mcp-file schema only when the client declares a known revision of the extension" do
      with_ext = mcp("tools/list").dig("result", "tools").find { |t| t["name"] == "upload_receipt" }
      expect(with_ext.dig("inputSchema", "required")).to eq(["file"])
      expect(with_ext.dig("inputSchema", "properties", "file", "x-mcp-file")).to eq(
        "accept"  => ["image/*", "application/pdf", "text/csv"],
        "maxSize" => Receipt::MAX_FILE_SIZE
      )

      without_ext = mcp("tools/list", meta: modern_meta(extensions: {})).dig("result", "tools").find { |t| t["name"] == "upload_receipt" }
      expect(without_ext.dig("inputSchema", "properties")).not_to have_key("file")

      unknown_rev = mcp("tools/list", meta: modern_meta(extensions: { "io.modelcontextprotocol/files" => { upload: {}, revision: "2099-01-01" } }))
                    .dig("result", "tools").find { |t| t["name"] == "upload_receipt" }
      expect(unknown_rev.dig("inputSchema", "properties")).not_to have_key("file")
    end
  end

  describe "out-of-band upload flow" do
    it "attaches a receipt to a transaction via input_required, PUT, and retry" do
      hcb_code = create_transaction
      arguments = { file: file_input(digest: { algorithm: "sha-256", value: receipt_digest }), transaction_id: hcb_code.ledger_item.public_id }

      result = call_tool("upload_receipt", arguments)["result"]
      expect(result["resultType"]).to eq("input_required")
      expect(result).not_to have_key("inputRequests")

      target = result.dig("_meta", "io.modelcontextprotocol/files", "uploads").sole
      expect(target).to include(
        "fileId"      => "file-1",
        "method"      => "PUT",
        "headers"     => { "Content-Type" => "application/octet-stream" },
        "credentials" => "omit"
      )
      expect(target["url"]).to include("/mcp/receipts/staged?token=")

      expect { stage_put(target) }.to have_enqueued_job(McpStagedUploadCleanupJob)
      expect(response).to have_http_status(:created)
      expect(Receipt.count).to eq(0)

      final = call_tool("upload_receipt", arguments, request_state: result["requestState"])["result"]
      expect(final["resultType"]).to eq("complete")
      expect(final["isError"]).to be_falsey
      expect(Receipt.sole).to have_attributes(user:, receiptable: hcb_code.ledger_item, upload_method: "mcp")
      expect(Receipt.sole.file.blob).to have_attributes(filename: "receipt.png", content_type: "image/png", byte_size: receipt_bytes.bytesize)
      expect(final.dig("structuredContent", "attached_to", "transaction_id")).to eq(hcb_code.ledger_item.public_id)

      # Cleanup job leaves finalized blobs alone.
      blob = Receipt.sole.file.blob
      McpStagedUploadCleanupJob.perform_now(blob.id)
      expect(ActiveStorage::Blob.exists?(blob.id)).to be(true)
    end

    it "sends a receipt with no transaction_id to the receipt bin and sniffs application/octet-stream" do
      arguments = { file: file_input(name: "scan", mimeType: "application/octet-stream") }

      result = call_tool("upload_receipt", arguments)["result"]
      stage_put(result.dig("_meta", "io.modelcontextprotocol/files", "uploads", 0))
      final = call_tool("upload_receipt", arguments, request_state: result["requestState"])["result"]

      expect(final["isError"]).to be_falsey
      expect(Receipt.sole).to have_attributes(user:, receiptable: nil, upload_method: "mcp")
      expect(Receipt.sole.file.blob).to have_attributes(filename: "scan.png", content_type: "image/png")
      expect(final.dig("structuredContent", "attached_to")).to eq("receipt_bin")
    end

    it "uses https target URLs when force_ssl is enabled and purges abandoned staged blobs" do
      allow(Rails.application.config).to receive(:force_ssl).and_return(true)

      target = call_tool("upload_receipt", { file: file_input }).dig("result", "_meta", "io.modelcontextprotocol/files", "uploads", 0)
      expect(target["url"]).to start_with("https://")

      stage_put(target)
      blob = ActiveStorage::Blob.last
      McpStagedUploadCleanupJob.perform_now(blob.id)

      expect(ActiveStorage::Blob.exists?(blob.id)).to be(false)
      expect(Receipt.count).to eq(0)
    end
  end

  describe "validation, capabilities, and staged PUT guards" do
    it "returns -32021 when upload capability was not declared and rejects empty, inline, oversized, bad-type, and unauthorized calls" do
      missing_cap = call_tool("upload_receipt", { file: file_input }, meta: modern_meta(extensions: { "io.modelcontextprotocol/files" => {} }))
      expect(missing_cap.dig("error", "code")).to eq(-32021)
      expect(missing_cap.dig("error", "data", "requiredCapabilities")).to eq(
        "extensions" => { "io.modelcontextprotocol/files" => { "upload" => {} } }
      )

      expect(call_tool("upload_receipt", { file: file_input(size: 0) }).dig("result", "isError")).to be(true)
      expect(call_tool("upload_receipt", { file: file_input(data: Base64.strict_encode64(receipt_bytes)) }).dig("result", "isError")).to be(true)
      expect(call_tool("upload_receipt", { file: file_input(size: Receipt::MAX_FILE_SIZE + 1) }).dig("result", "isError")).to be(true)
      expect(call_tool("upload_receipt", { file: file_input(mimeType: "text/plain", name: "notes.txt") }).dig("result", "isError")).to be(true)
      expect(call_tool("upload_receipt", { file: file_input(mimeType: "text/csv", name: "items.csv") }).dig("result", "isError")).to be(true)

      readable_event = create(:event)
      create(:organizer_position, user:, event: readable_event, role: :reader)
      expect(call_tool("upload_receipt", { file: file_input, transaction_id: create_transaction(event: readable_event).ledger_item.public_id }).dig("result", "isError")).to be(true)

      user.update!(access_level: :auditor)
      expect(call_tool("upload_receipt", { file: file_input(mimeType: "text/csv", name: "items.csv") }).dig("result", "resultType")).to eq("input_required")
    end

    it "enforces single write, size/digest checks, expiry, token revocation, permissions, size middleware, and rate limiting on PUT" do
      hcb_code = create_transaction
      target = call_tool("upload_receipt", { file: file_input(digest: { algorithm: "sha-256", value: receipt_digest }), transaction_id: hcb_code.ledger_item.public_id })
               .dig("result", "_meta", "io.modelcontextprotocol/files", "uploads", 0)

      stage_put(target, "short")
      expect(response).to have_http_status(:bad_request)

      stage_put(target, "x" * receipt_bytes.bytesize)
      expect(response).to have_http_status(:bad_request)

      stage_put(target)
      expect(response).to have_http_status(:created)

      stage_put(target)
      expect(response).to have_http_status(:conflict)

      target2 = call_tool("upload_receipt", { file: file_input, transaction_id: hcb_code.ledger_item.public_id })
                .dig("result", "_meta", "io.modelcontextprotocol/files", "uploads", 0)
      travel(McpService::FileUpload::TARGET_EXPIRES_IN + 1.second) { stage_put(target2) }
      expect(response).to have_http_status(:forbidden)

      env = Rack::MockRequest.env_for("/mcp/receipts/staged?token=abc", method: "PUT", input: "", "CONTENT_TYPE" => "application/octet-stream")
      env["CONTENT_LENGTH"] = (Receipt::MAX_FILE_SIZE + 1).to_s
      status, = McpReceiptUploadSizeLimit.new(->(_) { [200, {}, []] }).call(env)
      expect(status).to eq(413)

      allow(Rails).to receive(:cache).and_return(ActiveSupport::Cache::MemoryStore.new)
      stub_const("McpService::FileUpload::STAGED_UPLOADS_PER_WINDOW", 0)
      stage_put(target2)
      expect(response).to have_http_status(:too_many_requests)

      token.revoke
      stage_put(target2)
      expect(response).to have_http_status(:forbidden)
    end
  end

  describe "retry security and log redaction" do
    it "rejects tampered, empty, expired, cross-tool, cross-argument, cross-principal, and replayed requestState with -32602" do
      hcb_code = create_transaction
      arguments = { file: file_input, transaction_id: hcb_code.ledger_item.public_id }
      result = call_tool("upload_receipt", arguments)["result"]
      state = result["requestState"]
      stage_put(result.dig("_meta", "io.modelcontextprotocol/files", "uploads", 0))

      expect(call_tool("upload_receipt", arguments, request_state: "tampered").dig("error", "code")).to eq(-32602)
      expect(call_tool("upload_receipt", arguments, request_state: "").dig("error", "code")).to eq(-32602)
      expect(call_tool("upload_receipt", { file: file_input }, request_state: state).dig("error", "code")).to eq(-32602)
      expect(call_tool("get_transaction", { transaction_id: hcb_code.ledger_item.public_id }, request_state: state).dig("error", "code")).to eq(-32602)
      expect(call_tool("upload_receipt", arguments, request_state: state, token: create(:api_token, user:, scopes: "mcp")).dig("error", "code")).to eq(-32602)

      travel(McpService::FileUpload::STATE_EXPIRES_IN + 1.second) do
        expect(call_tool("upload_receipt", arguments, request_state: state).dig("error", "code")).to eq(-32602)
      end

      # First valid retry succeeds; replaying it returns -32602 without creating a duplicate receipt.
      expect(call_tool("upload_receipt", arguments, request_state: state).dig("result", "isError")).to be_falsey
      expect(call_tool("upload_receipt", arguments, request_state: state).dig("error", "code")).to eq(-32602)
      expect(Receipt.count).to eq(1)
    end

    it "returns isError: true when bytes are missing or fail Receipt validation, and redacts sensitive params from logs" do
      logged = []
      subscriber = ActiveSupport::Notifications.subscribe("start_processing.action_controller") { |e| logged << e.payload }

      missing_state = call_tool("upload_receipt", { file: file_input }).dig("result", "requestState")
      expect(call_tool("upload_receipt", { file: file_input }, request_state: missing_state).dig("result", "isError")).to be(true)
      expect(logged.last[:params].dig("params", "requestState")).to eq("[FILTERED]")

      html = "<!DOCTYPE html><html><body>not a receipt</body></html>"
      bad_args = { file: file_input(name: "mystery", mimeType: "application/octet-stream", size: html.bytesize) }
      result = call_tool("upload_receipt", bad_args)["result"]
      stage_put(result.dig("_meta", "io.modelcontextprotocol/files", "uploads", 0), html)
      expect(logged.last[:path]).to eq("/mcp/receipts/staged?token=[FILTERED]")

      blob = ActiveStorage::Blob.last
      expect(call_tool("upload_receipt", bad_args, request_state: result["requestState"]).dig("result", "isError")).to be(true)
      expect(blob.service.exist?(blob.key)).to be(false)
      expect(call_tool("upload_receipt", bad_args, request_state: result["requestState"]).dig("error", "code")).to eq(-32602)
      expect(Receipt.count).to eq(0)
    ensure
      ActiveSupport::Notifications.unsubscribe(subscriber)
    end
  end
end
