# frozen_string_literal: true

require "rails_helper"

RSpec.describe Api::V4::ChecksController do
  render_views

  let_it_be(:user) { create(:user) }
  let_it_be(:event) { create(:event, :with_positive_balance) }

  before_all do
    create(:organizer_position, user:, event:)
  end

  before do
    token = create(:api_token, user:)
    request.headers["Authorization"] = "Bearer #{token.plaintext_token}"
  end

  describe "#create" do
    it "attaches the uploaded receipt to the check's ledger item" do
      post(:create, params: {
             event_id: event.public_id,
             format: :json,
             check: {
               amount_cents: 123_45,
               payment_for: "Snacks",
               memo: "Test memo",
               recipient_name: "Orpheus",
               recipient_email: "orpheus@example.com",
               address_line1: "15 Falls Rd.",
               address_city: "Shelburne",
               address_state: "VT",
               address_zip: "05482",
               file: fixture_file_upload("receipt.png", "image/png"),
             }
           })

      expect(response).to have_http_status(:created), response.body

      hcb_code = event.increase_checks.sole.local_hcb_code.reload
      expect(hcb_code.ledger_item).to be_present
      expect(hcb_code.ledger_item.receipts.count).to eq(1)
      expect(Receipt.where(receiptable: hcb_code)).to be_empty
    end
  end

  describe "#show" do
    # Pundit answered ApplicationPolicy#show? (false) here, a 403.
    it "refuses with 403, not a server error" do
      check = event.increase_checks.create!(
        amount: 123_45, payment_for: "Snacks", memo: "Test memo", recipient_name: "Orpheus",
        recipient_email: "orpheus@example.com", address_line1: "15 Falls Rd.", address_city: "Shelburne",
        address_state: "VT", address_zip: "05482", user:
      )

      get :show, params: { id: check.public_id, format: :json }

      expect(response).to have_http_status(:forbidden)
      expect(response.parsed_body).to eq("error" => "not_authorized")
    end
  end
end
