# frozen_string_literal: true

require "rails_helper"

# Lists, idempotency, payment limits and confirmations, on the fixtures resource.
RSpec.describe "v5 shared behavior", type: :request do
  let_it_be(:event) { create(:event, is_public: false) }
  let_it_be(:manager) { create(:user) }
  before_all { create(:organizer_position, user: manager, event:, role: :manager) }

  let(:body) { { organization_id: event.public_id, name: "new", amount_cents: 10_00 } }

  v5_role_matrix("fixtures.list", allowed: :reader) { |token, event| v5_request "fixtures.list", query: { organization_id: event.public_id }, token: }
  v5_role_matrix("fixtures.list", allowed: :reader, public: true) { |token, event| v5_request "fixtures.list", query: { organization_id: event.public_id }, token: }
  v5_role_matrix("fixtures.pay", allowed: :member) { |token, event| v5_request "fixtures.pay", body: { organization_id: event.public_id, name: "new", amount_cents: 1 }, token: }
  v5_role_matrix("fixtures.archive", allowed: :manager) do |token, event|
    v5_request "fixtures.archive", path_params: { id: ApiV5Fixture.create!(event:, name: "a", amount_cents: 1, status: "active").public_id }, token:
  end

  it_behaves_like "a v5 list", "fixtures.list" do
    let(:list_token) { v5_token(manager, scopes: "tags:read") }
    def create_list_item(index) = ApiV5Fixture.create!(event:, name: "item #{index}", amount_cents: 1, status: "active")
  end

  %w[fixtures.create fixtures.pay].each do |operation_id|
    it_behaves_like "a v5 idempotent create", operation_id, count: -> { ApiV5Fixture.count } do
      let(:create_token) { v5_token(manager, scopes: "tags:write transfers:write") }
      let(:create_body) { body }
      let(:other_body) { body.merge(name: "other") }
    end
  end

  it_behaves_like "a v5 confirmed operation", "fixtures.pay", state: -> { ApiV5Fixture.count } do
    let(:confirmed_user) { manager }
    let(:confirmed_request) { { body: } }
  end

  it_behaves_like "a v5 confirmed operation", "fixtures.archive", state: -> { target.reload.status } do
    let(:target) { ApiV5Fixture.create!(event:, name: "a", amount_cents: 1, status: "active") }
    let(:confirmed_user) { manager }
    let(:confirmed_request) { { path_params: { id: target.public_id } } }
  end

  it_behaves_like "a v5 payment-limited operation", "fixtures.pay" do
    let(:limited_user) { manager }
    let(:limited_request) { { body: } }
    let(:limited_amount_cents) { 10_00 }
  end

  describe "confirmations" do
    let(:token) { v5_token(manager, scopes: "transfers:write", mcp: true) }

    def ask(**changes) = v5_request("fixtures.pay", body: body.merge(changes), token:, approve: false)
    def confirmation_id = v5_body.dig(:error, :confirmation, :id)

    it "asks once for the same request, and only covers that request" do
      ask
      id = confirmation_id
      ask
      expect(confirmation_id).to eq(id)
      v5_approve(id)

      v5_request("fixtures.pay", body: body.merge(amount_cents: 11_00), token:, confirmation_id: id)
      expect(v5_body.dig(:error, :code)).to eq("confirmation_mismatch")
      v5_request("fixtures.pay", body:, token: v5_token(manager, scopes: "transfers:write", mcp: true), confirmation_id: id)
      expect(v5_body.dig(:error, :code)).to eq("confirmation_mismatch")
      expect(ApiV5Fixture.count).to eq(0)
    end

    it "doesn't run once refused or run out" do
      ask
      ApiConfirmation.last.answer!(:denied, session: nil)
      v5_request("fixtures.pay", body:, token:, confirmation_id: ApiConfirmation.last.public_id)
      expect(v5_body.dig(:error, :code)).to eq("confirmation_denied")

      ask(name: "late")
      id = confirmation_id
      v5_approve(id)
      travel 31.minutes
      v5_request("fixtures.pay", body: body.merge(name: "late"), token:, confirmation_id: id)
      expect(v5_body.dig(:error, :code)).to eq("confirmation_expired")
    end

    it "can be used again when the request failed" do
      ask
      id = confirmation_id
      v5_approve(id)
      event.update!(name: event.name)
      ApiV5Fixture.create!(event:, name: "new", amount_cents: 1, status: "active")
      v5_request("fixtures.pay", body:, token:, confirmation_id: id)
      expect(response).to be_v5_error(422, "validation_failed", param: "name")

      ApiV5Fixture.delete_all
      v5_request("fixtures.pay", body:, token:, confirmation_id: id)
      expect(response).to have_http_status(:created)
    end

    it "isn't asked for what can't happen" do
      outsider = v5_token(create(:user), scopes: "transfers:write", mcp: true)
      v5_request("fixtures.pay", body:, token: outsider, approve: false)
      expect(response).to be_v5_error(404, "not_found", param: "organization_id")
      expect(ApiConfirmation.count).to eq(0)
    end

    it "limits how many can wait" do
      ApiConfirmation::MAX_PENDING.times { |index| ask(name: "n#{index}") }
      ask(name: "more")
      expect(response).to be_v5_error(429, "rate_limited")
    end
  end

  it "asks only one of two requests with the same key to wait" do
    skip "about HTTP" if V5Helpers.mcp?

    token = v5_token(manager, scopes: "tags:write")
    authorization = ApiAuthorization.last
    operation = Api::V5::OperationRegistry.fetch("fixtures.create")
    fingerprint = Api::V5::RequestDigest.call(operation_id: operation.id, path_params: {}, query: {}, body: body.stringify_keys)
    key = ApiIdempotencyKey.create!(api_authorization: authorization, key: "k", operation_id: operation.id, request_fingerprint: fingerprint, state: :in_progress, locked_at: Time.current, expires_at: 1.day.from_now)

    v5_request("fixtures.create", body:, token:, idempotency_key: "k")
    expect(response).to be_v5_error(409, "idempotency_in_progress")
    # Whoever had it is gone
    key.update!(locked_at: 2.minutes.ago)
    v5_request("fixtures.create", body:, token:, idempotency_key: "\"k\"")
    expect(response).to have_http_status(:created)
  end
end
