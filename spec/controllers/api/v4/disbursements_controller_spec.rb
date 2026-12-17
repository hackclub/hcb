# frozen_string_literal: true

require "rails_helper"

RSpec.describe Api::V4::DisbursementsController do
  render_views

  let(:user) { create(:user) }
  let(:source_event) { create(:event, :with_positive_balance) }
  let(:destination_event) { create(:event) }

  before do
    create(:organizer_position, user:, event: source_event)
    create(:organizer_position, user:, event: destination_event)
    token = create(:api_token, user:)
    request.headers["Authorization"] = "Bearer #{token.token}"
  end

  describe "#create" do
    it "makes an internal transfer" do
      post(:create, params: { event_id: source_event.public_id, to_organization_id: destination_event.public_id, name: "Test", amount_cents: 100_00 }, as: :json)

      expect(response).to have_http_status(:created)
      disbursement = Disbursement.last
      expect(response.headers["Location"]).to end_with("/api/v4/transfers/#{disbursement.public_id}")
      expect(disbursement.transfer_type).to eq("transfer")
      expect(disbursement.source_transaction_category.slug).to eq("internal-transfer")
    end

    it "only fronts transfers into organizations the user manages" do
      user = create(:user)
      source_event = create(:event, :with_positive_balance, organizers: [user], plan_type: Event::Plan::HackClubAffiliate)
      own_event = create(:event, organizers: [user])
      public_event = create(:event)

      token = create(:api_token, user:)
      request.headers["Authorization"] = "Bearer #{token.token}"

      post(:create, params: { event_id: source_event.public_id, to_organization_id: own_event.public_id, name: "Own", amount_cents: 40_00 }, as: :json)
      expect(response).to have_http_status(:created)
      expect(Disbursement.last.canonical_pending_transactions.map(&:fronted)).to eq([true, true])

      post(:create, params: { event_id: source_event.public_id, to_organization_id: public_event.public_id, name: "Public", amount_cents: 40_00 }, as: :json)
      expect(response).to have_http_status(:created)
      expect(Disbursement.last.canonical_pending_transactions.map(&:fronted)).to eq([false, false])
    end
  end

  describe "#show" do
    let(:source_event) { create(:event) }
    let(:destination_event) { create(:event) }
    let(:disbursement) { create(:disbursement, source_event:, event: destination_event) }

    def authenticate(user, scopes: nil)
      token = create(:api_token, user:, scopes:)
      request.headers["Authorization"] = "Bearer #{token.token}"
    end

    it "returns the transfer to a member of the sending organization" do
      user = create(:user)
      create(:organizer_position, user:, event: source_event)
      authenticate(user)

      get :show, params: { id: disbursement.public_id }, as: :json

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body).to include("id" => disbursement.public_id, "object" => "disbursement")
    end

    it "returns the transfer to a member of the receiving organization" do
      user = create(:user)
      create(:organizer_position, user:, event: destination_event)
      authenticate(user)

      get :show, params: { id: disbursement.public_id }, as: :json

      expect(response).to have_http_status(:ok)
    end

    it "doesn't return the transfer to an unrelated user" do
      authenticate(create(:user))

      get :show, params: { id: disbursement.public_id }, as: :json

      expect(response).to have_http_status(:forbidden)
    end

    it "returns 404 for an unknown ID" do
      get :show, params: { id: "xfr_notreal" }, as: :json

      expect(response).to have_http_status(:not_found)
    end

    it "lets a restricted token through with transactions:read" do
      authenticate(user, scopes: "restricted transactions:read")

      get :show, params: { id: disbursement.public_id }, as: :json

      expect(response).to have_http_status(:ok)
    end

    it "refuses a restricted token without transactions:read" do
      authenticate(user, scopes: "restricted read")

      get :show, params: { id: disbursement.public_id }, as: :json

      expect(response).to have_http_status(:forbidden)
      expect(response.parsed_body).to eq("error" => "not_authorized")
    end
  end
end
