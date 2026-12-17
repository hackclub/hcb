# frozen_string_literal: true

require "rails_helper"

RSpec.describe Api::V4::WiresController do
  render_views

  let(:user) { create(:user) }
  let(:event) { create(:event, :with_positive_balance) }

  before do
    create(:organizer_position, user:, event:)
    token = create(:api_token, user:)
    request.headers["Authorization"] = "Bearer #{token.token}"
    stub_request(:get, "https://api.column.com/institutions/NOSCCATT")
      .to_return_json(status: 200, body: { country_code: "CA" })
  end

  describe "#create" do
    it "attaches the uploaded receipt to the wire's ledger item" do
      post(:create, params: {
             event_id: event.public_id,
             format: :json,
             wire: {
               memo: "Test Wire",
               amount_cents: 500_00,
               payment_for: "Snacks",
               recipient_name: "Orpheus",
               recipient_email: "orpheus@example.com",
               account_number: "123456789",
               bic_code: "NOSCCATT",
               recipient_country: "CA",
               currency: "USD",
               address_line1: "1 Main Street",
               address_city: "Ottawa",
               address_postal_code: "K1A 0A6",
               address_state: "Ontario",
               file: fixture_file_upload("receipt.png", "image/png"),
             }
           })

      expect(response).to have_http_status(:created), response.body

      hcb_code = event.wires.sole.local_hcb_code.reload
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
    let(:wire) { create(:wire, event:, user:) }

    before do
      stub_request(:get, "https://api.column.com/institutions/DEUTDEDB")
        .to_return_json(status: 200, body: { country_code: "DE" })
    end

    it "returns the wire by public ID" do
      get :show, params: { id: wire.public_id }, as: :json

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body).to include("id" => wire.public_id, "object" => "wire")
    end

    it "returns the wire to a reader of the organization" do
      reader = create(:user)
      create(:organizer_position, user: reader, event:, role: :reader)
      authenticate(reader)

      get :show, params: { id: wire.public_id }, as: :json

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body).to include("id" => wire.public_id)
    end

    it "doesn't return the wire to an unrelated user" do
      authenticate(create(:user))

      get :show, params: { id: wire.public_id }, as: :json

      expect(response).to have_http_status(:forbidden)
      expect(response.parsed_body).to eq("error" => "not_authorized")
    end

    it "returns 404 for an unknown ID" do
      get :show, params: { id: "wir_notreal" }, as: :json

      expect(response).to have_http_status(:not_found)
      expect(response.parsed_body).to include("error" => "resource_not_found")
    end

    it "lets a restricted token through with transactions:read" do
      authenticate(user, scopes: "restricted transactions:read")

      get :show, params: { id: wire.public_id }, as: :json

      expect(response).to have_http_status(:ok)
    end

    it "refuses a restricted token without transactions:read" do
      authenticate(user, scopes: "restricted read")

      get :show, params: { id: wire.public_id }, as: :json

      expect(response).to have_http_status(:forbidden)
      expect(response.parsed_body).to eq("error" => "not_authorized")
    end
  end
end
