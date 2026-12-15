# frozen_string_literal: true

require "rails_helper"

RSpec.describe "HCB MCP tools", type: :request do
  include_context "card locking charges"

  let(:token) { create_mcp_token(user:) }
  let(:receipt_png) { File.binread(Rails.root.join("spec/fixtures/files/receipt.png")) }

  before do
    enable_mcp(user)
    create(:organizer_position, user:, event:)
  end

  def call_tool(name, arguments = {}, token: self.token.token)
    mcp_call_tool(name, arguments, token:)
  end

  describe "list_organizations" do
    it "lists the user's organizations" do
      result = call_tool("list_organizations")

      expect(result["structuredContent"]["organizations"]).to contain_exactly(include("id" => event.public_id, "name" => event.name))
    end
  end

  describe "list_transactions_missing_receipts" do
    it "lists the user's own card charges missing a receipt" do
      charge = create_settled_card_charge(user:, settled_at: 1.day.ago, amount_cents: -48_72)
      create_settled_card_charge(user:, settled_at: 2.days.ago, uploaded_at: 1.day.ago)

      result = call_tool("list_transactions_missing_receipts")

      expect(result["isError"]).to be(false)
      expect(result["structuredContent"]["transactions"]).to contain_exactly(
        include("id" => charge.hcb_code.public_id, "amount_cents" => -48_72, "missing_receipt" => true)
      )
      expect(result["structuredContent"]["next_page"]).to be_nil
    end

    it "pages through results" do
      3.times { |i| create_settled_card_charge(user:, settled_at: (i + 1).days.ago) }

      first = call_tool("list_transactions_missing_receipts", { per_page: 2 })["structuredContent"]
      second = call_tool("list_transactions_missing_receipts", { per_page: 2, page: first["next_page"] })["structuredContent"]

      expect(first["transactions"].size).to eq(2)
      expect(second["transactions"].size).to eq(1)
      expect(second["next_page"]).to be_nil
    end

    it "lists an organization's transactions missing a receipt, including other members' charges" do
      teammate = create(:user)
      create(:organizer_position, user: teammate, event:)
      charge = create_settled_card_charge(user: teammate, settled_at: 1.day.ago)

      result = call_tool("list_transactions_missing_receipts", { organization_id: event.public_id })

      expect(result["structuredContent"]["transactions"].pluck("id")).to include(charge.hcb_code.public_id)
    end

    it "refuses organizations the user isn't part of" do
      result = call_tool("list_transactions_missing_receipts", { organization_id: create(:event).public_id })

      expect(result["isError"]).to be(true)
      expect(result["content"].first["text"]).to include("don't have access")
    end
  end

  describe "list_transactions" do
    it "filters by amount" do
      match = create_settled_card_charge(user:, settled_at: 1.day.ago, amount_cents: -25_00)
      create_settled_card_charge(user:, settled_at: 1.day.ago, amount_cents: -99_00)

      result = call_tool("list_transactions", { organization_id: event.public_id, min_amount_cents: 20_00, max_amount_cents: 30_00 })

      expect(result["structuredContent"]["transactions"].pluck("id")).to eq([match.hcb_code.public_id])
    end
  end

  describe "get_transaction" do
    it "returns a transaction the user can see" do
      charge = create_settled_card_charge(user:, settled_at: 1.day.ago)

      result = call_tool("get_transaction", { transaction_id: charge.hcb_code.public_id })

      expect(result["structuredContent"]).to include("id" => charge.hcb_code.public_id, "organization" => include("id" => event.public_id))
    end

    it "hides transactions of other organizations" do
      other_charge = create_settled_card_charge(user: create(:user), settled_at: 1.day.ago, charge_event: create(:event))

      result = call_tool("get_transaction", { transaction_id: other_charge.hcb_code.public_id })

      expect(result["isError"]).to be(true)
    end

    it "explains unknown IDs" do
      result = call_tool("get_transaction", { transaction_id: "txn_nope" })

      expect(result["isError"]).to be(true)
      expect(result["content"].first["text"]).to include("txn_")
    end
  end

  describe "uploading receipts" do
    let(:charge) { create_settled_card_charge(user:, settled_at: 1.day.ago) }

    it "uploads through an upload link and attaches the receipt" do
      prepared = call_tool("prepare_receipt_upload", { filename: "costco.png" })["structuredContent"]
      expect(prepared["curl_example"]).to include("curl -sS -T costco.png")

      put prepared["upload_url"], params: receipt_png, headers: { "Content-Type" => "application/octet-stream" }
      expect(response).to have_http_status(:created)
      upload_id = response.parsed_body["upload_id"]

      result = call_tool("add_receipt_to_transaction", { transaction_id: charge.hcb_code.public_id, upload_id: })

      expect(result["isError"]).to be(false)
      receipt = Receipt.sole
      expect(receipt).to have_attributes(receiptable: charge, user:, upload_method: "mcp")
      expect(receipt.file.filename.to_s).to eq("costco.png")
      expect(result["structuredContent"]["transaction"]).to include("missing_receipt" => false, "receipt_count" => 1)

      listed = call_tool("list_receipts", { transaction_id: charge.hcb_code.public_id })
      expect(listed["structuredContent"]["receipts"]).to contain_exactly(include("id" => receipt.public_id))
    end

    it "attaches a small file sent inline as base64" do
      result = call_tool("add_receipt_to_transaction", {
                           transaction_id: charge.hcb_code.public_id,
                           file_base64: Base64.strict_encode64(receipt_png),
                           filename: "receipt.png",
                         })

      expect(result["isError"]).to be(false)
      expect(Receipt.sole).to have_attributes(receiptable: charge, upload_method: "mcp")
    end

    it "puts receipts in the Receipt Bin when asked" do
      result = call_tool("add_receipt_to_receipt_bin", { file_base64: Base64.strict_encode64(receipt_png), filename: "receipt.png" })

      expect(result["isError"]).to be(false)
      expect(Receipt.sole).to have_attributes(receiptable: nil, user:)
      expect(call_tool("list_receipts")["structuredContent"]["receipts"].size).to eq(1)
    end

    it "rejects files that aren't receipts" do
      result = call_tool("add_receipt_to_receipt_bin", { file_base64: Base64.strict_encode64("#!/bin/sh\necho hi\n"), filename: "receipt.sh" })

      expect(result["isError"]).to be(true)
      expect(result["content"].first["text"]).to include("image, a PDF, or a CSV")
      expect(Receipt.count).to eq(0)
    end

    it "doesn't let another user attach someone's upload" do
      prepared = call_tool("prepare_receipt_upload", { filename: "receipt.png" })["structuredContent"]
      put prepared["upload_url"], params: receipt_png
      upload_id = response.parsed_body["upload_id"]

      other_user = create(:user)
      enable_mcp(other_user)
      result = call_tool("add_receipt_to_receipt_bin", { upload_id: }, token: create_mcp_token(user: other_user).token)

      expect(result["isError"]).to be(true)
      expect(Receipt.count).to eq(0)
    end

    it "rejects tampered upload links" do
      put "/mcp/uploads/not-a-real-token", params: receipt_png

      expect(response).to have_http_status(:not_found)
    end

    it "stops accepting uploads once the assistant is disconnected" do
      prepared = call_tool("prepare_receipt_upload", { filename: "receipt.png" })["structuredContent"]
      Doorkeeper::Application.revoke_tokens_and_grants_for(token.application_id, user)

      put prepared["upload_url"], params: receipt_png

      expect(response).to have_http_status(:forbidden)
    end

    it "only uploads to transactions in the user's organizations" do
      other_charge = create_settled_card_charge(user: create(:user), settled_at: 1.day.ago, charge_event: create(:event))

      result = call_tool("add_receipt_to_transaction", {
                           transaction_id: other_charge.hcb_code.public_id,
                           file_base64: Base64.strict_encode64(receipt_png),
                           filename: "receipt.png",
                         })

      expect(result["isError"]).to be(true)
      expect(Receipt.count).to eq(0)
    end

    it "needs the receipts:create scope" do
      read_only = create_mcp_token(user:, scopes: "restricted users:read ledgers:read receipts:read")

      result = call_tool("add_receipt_to_receipt_bin", { file_base64: Base64.strict_encode64(receipt_png), filename: "receipt.png" }, token: read_only.token)

      expect(result["isError"]).to be(true)
      expect(result["content"].first["text"]).to include("receipts:create")
    end
  end
end
