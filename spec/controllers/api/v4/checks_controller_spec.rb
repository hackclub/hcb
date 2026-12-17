# frozen_string_literal: true

require "rails_helper"

RSpec.describe Api::V4::ChecksController do
  render_views

  let(:user) { create(:user) }
  let(:event) { create(:event, :with_positive_balance) }

  before do
    create(:organizer_position, user:, event:)
    token = create(:api_token, user:)
    request.headers["Authorization"] = "Bearer #{token.token}"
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

  def authenticate(user, scopes: nil)
    token = create(:api_token, user:, scopes:)
    request.headers["Authorization"] = "Bearer #{token.token}"
  end

  describe "#index" do
    it "lets a restricted token through with transactions:read" do
      authenticate(user, scopes: "restricted transactions:read")

      get :index, params: { event_id: event.public_id }, as: :json

      expect(response).to have_http_status(:ok)
    end

    it "refuses a restricted token without transactions:read" do
      authenticate(user, scopes: "restricted read")

      get :index, params: { event_id: event.public_id }, as: :json

      expect(response).to have_http_status(:forbidden)
      expect(response.parsed_body).to eq("error" => "not_authorized")
    end
  end

  describe "#show" do
    let(:check) do
      event.increase_checks.create!(
        amount: 123_45, payment_for: "Snacks", memo: "Test memo", recipient_name: "Orpheus",
        recipient_email: "orpheus@example.com", address_line1: "15 Falls Rd.", address_city: "Shelburne",
        address_state: "VT", address_zip: "05482", user:
      )
    end

    it "returns the check by public ID" do
      get :show, params: { id: check.public_id }, as: :json

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body).to include("id" => check.public_id, "object" => "increase_check")
    end

    it "returns the check to a reader of the organization" do
      reader = create(:user)
      create(:organizer_position, user: reader, event:, role: :reader)
      authenticate(reader)

      get :show, params: { id: check.public_id }, as: :json

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body).to include("id" => check.public_id)
    end

    it "doesn't return the check to an unrelated user" do
      authenticate(create(:user))

      get :show, params: { id: check.public_id }, as: :json

      expect(response).to have_http_status(:forbidden)
      expect(response.parsed_body).to eq("error" => "not_authorized")
    end

    it "returns 404 for an unknown ID" do
      get :show, params: { id: "ick_notreal" }, as: :json

      expect(response).to have_http_status(:not_found)
      expect(response.parsed_body).to include("error" => "resource_not_found")
    end

    it "lets a restricted token through with transactions:read" do
      authenticate(user, scopes: "restricted transactions:read")

      get :show, params: { id: check.public_id }, as: :json

      expect(response).to have_http_status(:ok)
    end

    it "refuses a restricted token without transactions:read" do
      authenticate(user, scopes: "restricted read")

      get :show, params: { id: check.public_id }, as: :json

      expect(response).to have_http_status(:forbidden)
      expect(response.parsed_body).to eq("error" => "not_authorized")
    end
  end
end
