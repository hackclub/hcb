# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Api::V3 organizations", type: :request do
  let_it_be(:event) { create(:event, is_public: true) }

  describe "GET /organizations" do
    it "rejects per_page above the cap" do
      get "/api/v3/organizations", params: { per_page: 101 }

      expect(response).to have_http_status(:bad_request)
      expect(response.parsed_body).to include("error" => "per_page must be less than or equal 100")
    end

    it "allows per_page at the cap" do
      get "/api/v3/organizations", params: { per_page: 100 }

      expect(response).to have_http_status(:ok)
    end
  end

  describe "GET /organizations/:id" do
    it "includes the organization's category" do
      event.event_tags << EventTag.create!(name: EventTag::Tags::HACKATHON)

      get "/api/v3/organizations/#{event.slug}"

      expect(response.parsed_body).to include("category" => "hackathon")
    end

    # A private org is 404 before the policy is asked, so stub the denial.
    it "answers a denial with 403" do
      policy = Class.new(ActionPolicy::Base) { authorize :user, allow_nil: true }.new(event, user: nil)
      allow_any_instance_of(Authz::Checker).to receive(:authorize!).and_raise(ActionPolicy::Unauthorized.new(policy, :show?))

      get "/api/v3/organizations/#{event.slug}"

      expect(response).to have_http_status(:forbidden)
      expect(response.parsed_body).to eq("message" => "Not authorized.")
    end

    it "doesn't answer Action Policy's other errors as a denial" do
      allow_any_instance_of(Authz::Checker).to receive(:authorize!).and_raise(ActionPolicy::NotFound.new(event))

      get "/api/v3/organizations/#{event.slug}"

      expect(response).to have_http_status(:internal_server_error)
    end
  end

  describe "GET /organizations/:id/transactions" do
    before do
      ct = create(:canonical_transaction, amount_cents: -1234, memo: "Test transaction", date: Date.current)
      create(:canonical_event_mapping, event:, canonical_transaction: ct)
    end

    it "appends the .json format suffix to hrefs" do
      get "/api/v3/organizations/#{event.slug}/transactions"

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body.first["href"]).to end_with(".json")
    end
  end
end
