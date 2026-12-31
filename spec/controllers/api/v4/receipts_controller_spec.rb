# frozen_string_literal: true

require "rails_helper"

RSpec.describe Api::V4::ReceiptsController do
  render_views

  let_it_be(:user) { create(:user) }
  let_it_be(:event) { create(:event) }

  before_all do
    create(:organizer_position, user:, event:)
  end

  before do
    token = create(:api_token, user:)
    request.headers["Authorization"] = "Bearer #{token.plaintext_token}"
  end

  describe "#index" do
    it "lists a transaction's receipts by transaction_id" do
      hcb_code = create(:canonical_pending_transaction, event:).local_hcb_code

      get(:index, params: { transaction_id: hcb_code.public_id }, as: :json)

      expect(response).to have_http_status(:ok), response.body
      expect(response.parsed_body).to eq([])
    end

    it "lists a reimbursement expense's receipts by receiptable_id" do
      expense = create(:reimbursement_expense, report: create(:reimbursement_report, user:))

      get(:index, params: { receiptable_id: expense.public_id }, as: :json)

      expect(response).to have_http_status(:ok), response.body
      expect(response.parsed_body).to eq([])
    end

    it "refuses an expense on a report the user can't see" do
      expense = create(:reimbursement_expense)

      get(:index, params: { receiptable_id: expense.public_id }, as: :json)

      expect(response).to have_http_status(:forbidden)
    end

    it "returns the user's own receipt bin for their own ID" do
      get(:index, params: { receiptable_id: user.public_id }, as: :json)

      expect(response).to have_http_status(:ok), response.body
    end

    it "answers not found for another user's ID, whether or not they exist" do
      get(:index, params: { receiptable_id: create(:user).public_id }, as: :json)

      expect(response).to have_http_status(:not_found)
    end
  end

  describe "#create" do
    it "attaches the receipt to the transaction's ledger item" do
      hcb_code = create(:canonical_pending_transaction, event:).local_hcb_code

      post(:create, params: {
             transaction_id: hcb_code.public_id,
             file: fixture_file_upload("receipt.png", "image/png"),
             format: :json
           })

      expect(response).to have_http_status(:created), response.body
      expect(Receipt.sole).to have_attributes(user:, receiptable: hcb_code.ledger_item, upload_method: "api")
    end

    it "sends a receipt with no transaction to the receipt bin" do
      post(:create, params: { file: fixture_file_upload("receipt.png", "image/png"), format: :json })

      expect(response).to have_http_status(:created), response.body
      expect(Receipt.sole).to have_attributes(user:, receiptable: nil)
    end
  end
end
