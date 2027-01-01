# frozen_string_literal: true

require "rails_helper"

# The checks every v5 request goes through, on the fixtures resource (see
# spec/support/api/v5/fixture_resource.rb).
RSpec.describe "v5 request checks", type: :request do
  let_it_be(:event) { create(:event, is_public: false) }
  let_it_be(:manager) { create(:user) }
  before_all { create(:organizer_position, user: manager, event:, role: :manager) }

  let(:fixture) { ApiV5Fixture.create!(event:, name: "one", amount_cents: 5_00, status: "active", account_number: "000123") }
  let(:body) { { organization_id: event.public_id, name: "new", amount_cents: 10_00 } }
  let(:token) { v5_token(manager, scopes: "tags:write", mcp: false) }

  before { skip "about HTTP" if V5Helpers.mcp? }

  def retrieve(token:, **) = v5_request("fixtures.retrieve", path_params: { id: fixture.public_id }, token:, **)

  describe "tokens" do
    it "refuses a wrong, revoked, expired or v4 token, even where none is needed" do
      authorization = v5_authorization(manager, scopes: "tags:read", mcp: false)
      revoked = v5_token_for(authorization)
      authorization.revoke!
      expired = v5_token_for(v5_authorization(manager, scopes: "tags:read", mcp: false).tap { |it| it.update_columns(expires_at: 1.minute.ago) })
      v4 = create(:api_token, user: manager, scopes: "read write").plaintext_token
      mcp = v5_token(manager, scopes: "tags:read", mcp: true)

      ["nope", revoked, expired, v4, mcp].each do |bad|
        get "/api/v5/fixtures/#{fixture.public_id}", headers: { "Authorization" => "Bearer #{bad}" }
        expect(response).to be_v5_error(401, "invalid_auth")
        expect(response.headers["WWW-Authenticate"]).to eq("Bearer")
      end
    end

    it "refuses a v5 token on v4" do
      get "/api/v4/user", headers: { "Authorization" => "Bearer #{v5_token(manager, scopes: "tags:read", mcp: false)}" }
      expect(response).to have_http_status(:unauthorized)
    end

    it "is off without its flag" do
      Flipper.disable(:api_v5_2026)
      retrieve(token:)
      expect(response).to be_v5_error(404, "not_found")
    end

    it "gives a refreshed token only the scopes it asked for" do
      authorization = v5_authorization(manager, scopes: "tags:write", mcp: false)
      narrow = create(:api_token, user: manager, api_authorization: authorization, application_id: authorization.application_id, scopes: "tags:read").plaintext_token
      v5_request("fixtures.create", body:, token: narrow)
      expect(response).to be_v5_error(403, "insufficient_scope")
    end
  end

  describe "scopes" do
    it "names the one that's missing" do
      v5_request "fixtures.create", body:, token: v5_token(manager, scopes: "tags:read", mcp: false)
      expect(response).to be_v5_error(403, "insufficient_scope")
      expect(v5_body.dig(:error, :required_scope)).to eq("tags:write")
    end

    it "shows a token without the scope what anyone can see" do
      wrong = v5_token(manager, scopes: "cards:read", mcp: false)
      retrieve(token: wrong)
      expect(response).to be_v5_error(404, "not_found")

      event.update!(is_public: true)
      retrieve(token: wrong)
      expect(response).to have_http_status(:ok)
      expect(response.headers["X-Missing-Scope"]).to eq("tags:read")
      expect(v5_body).not_to include(:permissions, :account_number)
    end

    it "shows bank details only with their scope, and never to someone the rule refuses" do
      retrieve(token:)
      expect(v5_body).not_to have_key(:account_number)
      retrieve(token: v5_token(manager, scopes: "tags:read payment_details:read"))
      expect(v5_body[:account_number]).to eq("000123")

      reader = create(:organizer_position, event:, role: :reader).user
      retrieve(token: v5_token(reader, scopes: "tags:read payment_details:read"))
      expect(v5_body).not_to have_key(:account_number)
    end
  end

  describe "the request" do
    def problem(**) = v5_request("fixtures.create", body: body.merge(**), token:)

    it "checks the shape of the body" do
      problem(colour: "red")
      expect(response).to be_v5_error(400, "invalid_request", param: "colour")
      problem(name: "")
      expect(response).to be_v5_error(400, "invalid_request", param: "name")
      problem(name: "a" * 21, amount_cents: 0)
      expect(v5_body.dig(:error, :errors).map { |entry| entry.values_at(:param, :code) }).to contain_exactly(%w[name too_long], %w[amount_cents out_of_range])
      problem(details: { lines: [{ cents: 1 }, { cents: "2" }] })
      expect(response).to be_v5_error(400, "invalid_request", param: "details.lines[1].cents")
      problem(details: { lines: [{}] })
      expect(response).to be_v5_error(400, "invalid_request", param: "details.lines[0].cents")
    end

    it "refuses what the database can't hold" do
      problem(name: "a\u0000b")
      expect(response).to be_v5_error(400, "invalid_request", param: "name")
      problem(amount_cents: 2**64)
      expect(response).to be_v5_error(400, "invalid_request", param: "amount_cents")
    end

    it "refuses another content type, bad JSON, and a body that's too big" do
      v5_request "fixtures.create", body: "a=b", token:, headers: { "Content-Type" => "application/x-www-form-urlencoded" }
      expect(response).to be_v5_error(415, "invalid_request")
      ["{", "[]", "\"a\"", "{\"a\":\"\xff\"}"].each do |bad|
        v5_request("fixtures.create", body: bad, token:)
        expect(response.status).to eq(400), bad
      end
      v5_request "fixtures.create", body: { name: "a" * 1.megabyte }.to_json, token: token
      expect(response).to be_v5_error(413, "invalid_request")
    end

    it "reads each query value as its type" do
      fixture
      v5_request("fixtures.list", query: { names: "one,two", archived: false, minimum_cents: 5 }, token:)
      expect(v5_ids).to eq([fixture.public_id])

      { archived: "yes", minimum_cents: "5.5", nope: "1", limit: "ten" }.each do |name, value|
        v5_request("fixtures.list", query: { name => value }, token:)
        expect(response.status).to eq(400), name.to_s
      end
    end

    it "only expands what the operation allows" do
      retrieve(token:, query: { expand: "user" })
      expect(response).to be_v5_error(400, "invalid_request", param: "expand")
    end

    it "has no PUT, and answers unknown paths and methods with a 404" do
      put "/api/v5/fixtures/#{fixture.public_id}", headers: { "Authorization" => "Bearer #{token}" }
      expect(response).to be_v5_error(404, "not_found")
      delete "/api/v5/fixtures/#{fixture.public_id}"
      expect(response).to be_v5_error(404, "not_found")
    end
  end

  describe "the order of checks" do
    it "hides a record before saying anything about it" do
      outsider = v5_token(create(:user), scopes: "tags:write", mcp: false)
      v5_request "fixtures.archive", path_params: { id: fixture.public_id }, token: outsider
      expect(response).to be_v5_error(404, "not_found")
    end

    it "does nothing twice, then checks the state" do
      archive = ->(record) { v5_request "fixtures.archive", path_params: { id: record.public_id }, token: }
      archive.call(fixture)
      expect { archive.call(fixture) }.not_to emit_v5_event("fixture.updated")
      expect(response).to have_http_status(:ok)
      expect(v5_body).to include(status: "archived", permissions: include(archive: false))

      archive.call(ApiV5Fixture.create!(event:, name: "stuck", amount_cents: 1, status: "active"))
      expect(response).to be_v5_error(422, "invalid_state")
    end

    it "says permissions are what the caller, the token and the state allow" do
      retrieve(token:)
      expect(v5_body[:permissions]).to eq(archive: true)
      retrieve(token: v5_token(manager, scopes: "tags:read", mcp: false))
      expect(v5_body[:permissions]).to eq(archive: false)
    end
  end

  describe "limits" do
    around do |example|
      cache = Rails.cache
      Rails.cache = ActiveSupport::Cache::MemoryStore.new
      example.run
    ensure
      Rails.cache = cache
    end

    it "counts all of a user's tokens, and says when to come back" do
      stub_const("Api::V5::RateLimiter::LIMITS", Api::V5::RateLimiter::LIMITS.merge(read: { authorization: [2, 60], user: [3, 60], ip: [1, 60] }))
      freeze_time
      2.times { retrieve(token:) }
      expect(response).to have_http_status(:ok)
      retrieve(token:)
      expect(response).to be_v5_error(429, "rate_limited")
      expect(response.headers["Retry-After"].to_i).to be_between(1, 60)

      retrieve(token: v5_token(manager, scopes: "tags:read", mcp: false))
      expect(response).to have_http_status(:too_many_requests)

      event.update!(is_public: true)
      retrieve(token: nil)
      expect(response).to have_http_status(:ok)
      retrieve(token: nil)
      expect(v5_body.dig(:error, :message)).to include("with a token")
    end
  end

  describe "headers and logs" do
    it "only lets public responses be cached" do
      event.update_columns(is_public: true)
      retrieve(token: nil)
      expect(response.headers.values_at("Cache-Control", "Vary")).to match(["public, no-cache", a_string_including("Authorization")])
      retrieve(token:)
      expect(response.headers["Cache-Control"]).to eq("private, no-store")
    end

    it "logs names and IDs, never what was sent" do
      logged = []
      subscriber = ActiveSupport::Notifications.subscribe("process_action.action_controller") { |*, payload| logged << payload[:api] }
      v5_request("fixtures.create", body:, token:)
      expect(logged.last).to include(operation_id: "fixtures.create", transport: :http, application: "Budget Buddy", organization_id: event.id, rate_class: :write)
      expect(logged.last.to_s).not_to include(token)
    ensure
      ActiveSupport::Notifications.unsubscribe(subscriber)
    end

    it "ignores what only the app itself may say" do
      get "/api/v5/fixtures", env: { "hcb.api.authorization" => v5_authorization(manager, scopes: "tags:read"), "hcb.api.transport" => :mcp }
      expect(response).to be_v5_error(400, "invalid_request", param: "organization_id")
    end
  end
end
