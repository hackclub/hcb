# frozen_string_literal: true

require "rails_helper"

# These specs execute real SQL through Blazer's own database connection, which
# can't see records created inside the test transaction. Keep query statements
# self-contained (no reads of factory data).
RSpec.describe Api::V4::BlazerQueriesController do
  render_views

  let(:auditor) { create(:user, :make_auditor) }
  let(:query) { Blazer::Query.create!(name: "Echo", statement: "SELECT {value}::int AS value", data_source: "main") }

  def authenticate(viewer, scopes)
    token = create(:api_token, user: viewer, scopes:)
    request.headers["Authorization"] = "Bearer #{token.token}"
  end

  describe "#show" do
    def show_query(viewer:, scopes:, id: query.id)
      authenticate(viewer, scopes)
      get(:show, params: { id: }, as: :json)
    end

    it "returns the query's name, SQL and variables for an auditor whose token carries admin:blazer:read" do
      show_query(viewer: auditor, scopes: "restricted admin:blazer:read")

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body).to include(
        "id"        => query.id,
        "object"    => "blazer_query",
        "name"      => "Echo",
        "statement" => "SELECT {value}::int AS value",
        "variables" => ["value"]
      )
    end

    it "doesn't list the UI-only cohort_period variable for a cohort analysis query" do
      cohort = Blazer::Query.create!(
        name: "Cohort",
        statement: "/* cohort analysis */ SELECT {start} AS user_id, now() AS conversion_time",
        data_source: "main"
      )

      show_query(viewer: auditor, scopes: "admin:blazer:read", id: cohort.id)

      expect(response.parsed_body["variables"]).to eq(["start"])
    end

    it "returns 403 for a non-auditor even when the token carries admin:blazer:read" do
      show_query(viewer: create(:user), scopes: "admin:blazer:read")

      expect(response).to have_http_status(:forbidden)
    end

    it "returns 403 when the token only carries the blanket admin:read scope" do
      show_query(viewer: auditor, scopes: "admin:read")

      expect(response).to have_http_status(:forbidden)
    end

    it "returns 404 for a query that doesn't exist" do
      show_query(viewer: auditor, scopes: "admin:blazer:read", id: 0)

      expect(response).to have_http_status(:not_found)
    end

    it "returns 401 without a valid token" do
      request.headers["Authorization"] = "Bearer not-a-token"
      get(:show, params: { id: query.id }, as: :json)

      expect(response).to have_http_status(:unauthorized)
    end
  end

  describe "#run" do
    def run_query(viewer:, scopes:, variables: { value: 42 }, id: query.id)
      authenticate(viewer, scopes)
      post(:run, params: { id:, variables: }, as: :json)
    end

    it "runs the query for an auditor whose token carries admin:blazer:read" do
      run_query(viewer: auditor, scopes: "admin:blazer:read")

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body).to include(
        "object"   => "blazer_result",
        "query_id" => query.id,
        "columns"  => ["value"],
        "rows"     => [[42]]
      )
      expect(response.parsed_body).not_to have_key("cached_at")
    end

    it "works for a restricted token carrying admin:blazer:read" do
      run_query(viewer: auditor, scopes: "restricted admin:blazer:read")

      expect(response).to have_http_status(:ok)
    end

    it "works for an admin who is pretending not to be an admin" do
      admin = create(:user, :make_admin)
      admin.update!(pretend_is_not_admin: true)

      run_query(viewer: admin, scopes: "admin:blazer:read")

      expect(response).to have_http_status(:ok)
    end

    it "records a Blazer audit for the user" do
      expect { run_query(viewer: auditor, scopes: "admin:blazer:read") }.to change { Blazer::Audit.where(user: auditor).count }.by(1)
    end

    it "returns 403 for a non-auditor even when the token carries admin:blazer:read" do
      run_query(viewer: create(:user), scopes: "admin:blazer:read")

      expect(response).to have_http_status(:forbidden)
    end

    it "returns 403 when the token only carries the blanket admin:read scope" do
      run_query(viewer: auditor, scopes: "admin:read")

      expect(response).to have_http_status(:forbidden)
    end

    it "returns 403 when the token only carries admin:write" do
      run_query(viewer: create(:user, :make_admin), scopes: "admin:write")

      expect(response).to have_http_status(:forbidden)
    end

    it "returns 404 for a query that doesn't exist" do
      run_query(viewer: auditor, scopes: "admin:blazer:read", id: 0)

      expect(response).to have_http_status(:not_found)
    end

    it "returns 422 with the database error when the SQL fails" do
      broken = Blazer::Query.create!(name: "Broken", statement: "SELECT nope", data_source: "main")

      run_query(viewer: auditor, scopes: "admin:blazer:read", id: broken.id, variables: {})

      expect(response).to have_http_status(:unprocessable_content)
      expect(response.parsed_body["error"]).to eq("query_error")
      expect(response.parsed_body["messages"].first).to include("nope")
    end

    it "returns 400 for a cohort analysis query" do
      cohort = Blazer::Query.create!(
        name: "Cohort",
        statement: "/* cohort analysis */ SELECT 1 AS user_id, now() AS conversion_time",
        data_source: "main"
      )

      run_query(viewer: auditor, scopes: "admin:blazer:read", id: cohort.id, variables: {})

      expect(response).to have_http_status(:bad_request)
      expect(response.parsed_body["messages"]).to eq(["Cohort analysis queries can't be run through the API"])
    end

    it "returns 400 when a variable is missing" do
      run_query(viewer: auditor, scopes: "admin:blazer:read", variables: {})

      expect(response).to have_http_status(:bad_request)
      expect(response.parsed_body["messages"]).to eq(["Missing variables: value"])
    end

    it "treats a null variable as missing" do
      run_query(viewer: auditor, scopes: "admin:blazer:read", variables: { value: nil })

      expect(response).to have_http_status(:bad_request)
      expect(response.parsed_body["messages"]).to eq(["Missing variables: value"])
    end

    it "returns 400 when a variable is an array" do
      run_query(viewer: auditor, scopes: "admin:blazer:read", variables: { value: [1, 2] })

      expect(response).to have_http_status(:bad_request)
      expect(response.parsed_body["messages"]).to eq(["Variable value must be a string, number or boolean"])
    end

    it "returns 400 when variables isn't an object" do
      run_query(viewer: auditor, scopes: "admin:blazer:read", variables: "42")

      expect(response).to have_http_status(:bad_request)
      expect(response.parsed_body["messages"]).to eq(["variables must be an object"])
    end

    it "ignores variables the query doesn't use" do
      run_query(viewer: auditor, scopes: "admin:blazer:read", variables: { value: 7, other: "x" })

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body["rows"]).to eq([[7]])
    end
  end
end
