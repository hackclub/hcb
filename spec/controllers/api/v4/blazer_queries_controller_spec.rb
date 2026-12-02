# frozen_string_literal: true

require "rails_helper"

RSpec.describe Api::V4::BlazerQueriesController do
  describe "#show" do
    let(:query) { Blazer::Query.create!(name: "Echo", statement: "SELECT {value}::int AS value", data_source: "main") }

    def show_query(viewer:, scopes:)
      token = create(:api_token, user: viewer, scopes:)
      request.headers["Authorization"] = "Bearer #{token.token}"
      get(:show, params: { id: query.id }, as: :json)
    end

    it "returns the query's name, SQL and variables for an auditor whose token carries admin:blazer" do
      show_query(viewer: create(:user, :make_auditor), scopes: "restricted admin:blazer")

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body).to include(
        "id"        => query.id,
        "object"    => "blazer_query",
        "name"      => "Echo",
        "statement" => "SELECT {value}::int AS value",
        "variables" => ["value"]
      )
    end

    it "returns 403 for a non-auditor even when the token carries admin:blazer" do
      show_query(viewer: create(:user), scopes: "admin:blazer")

      expect(response).to have_http_status(:forbidden)
    end

    it "returns 404 for a query that doesn't exist" do
      token = create(:api_token, user: create(:user, :make_auditor), scopes: "admin:blazer")
      request.headers["Authorization"] = "Bearer #{token.token}"
      get(:show, params: { id: 0 }, as: :json)

      expect(response).to have_http_status(:not_found)
    end
  end

  describe "#run" do
    let(:query) { Blazer::Query.create!(name: "Echo", statement: "SELECT {value}::int AS value", data_source: "main") }

    def run_query(viewer:, scopes:, variables: { value: 42 })
      token = create(:api_token, user: viewer, scopes:)
      request.headers["Authorization"] = "Bearer #{token.token}"
      post(:run, params: { id: query.id, variables: }, as: :json)
    end

    it "runs the query for an auditor whose token carries admin:blazer" do
      run_query(viewer: create(:user, :make_auditor), scopes: "admin:blazer")

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body["columns"]).to eq(["value"])
      expect(response.parsed_body["rows"]).to eq([[42]])
    end

    it "works for a restricted token carrying admin:blazer" do
      run_query(viewer: create(:user, :make_auditor), scopes: "restricted admin:blazer")

      expect(response).to have_http_status(:ok)
    end

    it "records a Blazer audit for the user" do
      viewer = create(:user, :make_auditor)

      expect { run_query(viewer:, scopes: "admin:blazer") }.to change { Blazer::Audit.where(user: viewer).count }.by(1)
    end

    it "returns 403 for a non-auditor even when the token carries admin:blazer" do
      run_query(viewer: create(:user), scopes: "admin:blazer")

      expect(response).to have_http_status(:forbidden)
    end

    it "also works with the blanket admin:read scope" do
      run_query(viewer: create(:user, :make_auditor), scopes: "admin:read")

      expect(response).to have_http_status(:ok)
    end

    it "returns 403 when the token only carries admin:write" do
      run_query(viewer: create(:user, :make_admin), scopes: "admin:write")

      expect(response).to have_http_status(:forbidden)
    end

    it "returns 403 for a restricted token with admin:read but not admin:blazer" do
      run_query(viewer: create(:user, :make_auditor), scopes: "restricted admin:read")

      expect(response).to have_http_status(:forbidden)
    end

    it "returns 400 when a variable is missing" do
      run_query(viewer: create(:user, :make_auditor), scopes: "admin:blazer", variables: {})

      expect(response).to have_http_status(:bad_request)
      expect(response.parsed_body["messages"]).to eq(["Missing variables: value"])
    end
  end
end
