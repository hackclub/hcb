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

  describe "#destroy" do
    def receipt_activities = PublicActivity::Activity.where("key LIKE 'receipt.%'")

    it "logs one receipt.destroy on the transaction's ledger item" do
      ledger_item = create(:canonical_pending_transaction, event:).local_hcb_code.reload.ledger_item
      receipt = create_bin_receipt(user:)
      receipt.update!(receiptable: ledger_item)

      delete :destroy, params: { id: receipt.public_id, format: :json }

      expect(response).to have_http_status(:ok), response.body
      expect(receipt_activities.sole).to have_attributes(key: "receipt.destroy", trackable: ledger_item, owner: user, event_id: event.id)
    end

    it "logs nothing for a receipt in the bin" do
      receipt = create_bin_receipt(user:)

      expect { delete :destroy, params: { id: receipt.public_id, format: :json } }.not_to change(receipt_activities, :count)
      expect(response).to have_http_status(:ok), response.body
    end
  end
end
