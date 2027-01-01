# frozen_string_literal: true

# A list's envelope, limits and cursor. Needs `list_token`, `list_query` (may be
# {}), and `create_list_item(index)`, which creates one item the token can see.
#
#   it_behaves_like "a v5 list", "tags.list" do
#     let(:list_token) { v5_token(user, scopes: "tags:read") }
#     def create_list_item(index) = create(:tag, event:)
#   end
RSpec.shared_examples "a v5 list" do |operation_id, item_count: 5|
  let(:list_query) { {} }
  # Only for something that can't be worked out for the whole page at once
  let(:list_queries_per_item) { 0 }

  def v5_pages(operation_id, limit)
    after = nil
    pages = []
    loop do
      v5_request operation_id, query: { **list_query, limit:, after: }.compact, token: list_token
      expect(response).to have_http_status(:ok)
      pages << v5_body
      after = v5_body[:next_cursor]
      break unless v5_body[:has_more]
      raise "the list never ends" if pages.size > 50
    end
    pages
  end

  it "pages with no gap and no repeat" do
    item_count.times { |index| travel_to(index.minutes.ago) { create_list_item(index) } }

    v5_request(operation_id, query: { **list_query, limit: 100 }, token: list_token)
    all = v5_body[:data]
    pages = v5_pages(operation_id, 2)

    expect(all.size).to be >= item_count
    expect(pages.flat_map { |page| page[:data] }).to eq(all)
    expect(pages.last).to include(has_more: false, next_cursor: nil)
  end

  it "refuses a limit out of range, and a cursor from elsewhere" do
    [0, 101].each do |limit|
      v5_request operation_id, query: { **list_query, limit: }, token: list_token
      expect(response).to be_v5_error(400, "invalid_request", param: "limit")
    end

    v5_request operation_id, query: { **list_query, after: "nope" }, token: list_token
    expect(response).to be_v5_error(400, "invalid_request", param: "after")
  end

  it "takes the same number of queries however many items it returns" do
    2.times { |index| create_list_item(index) }
    v5_request(operation_id, query: list_query, token: list_token)
    few = v5_count_queries { v5_request(operation_id, query: list_query, token: list_token) }
    (2..7).each { |index| create_list_item(index) }
    many = v5_count_queries { v5_request(operation_id, query: list_query, token: list_token) }

    expect(many).to be <= few + 1 + list_queries_per_item * 5
  end

  def v5_count_queries(&)
    count = 0
    counter = ->(event) { count += 1 unless event.payload[:cached] || event.payload[:name].in?(%w[SCHEMA TRANSACTION]) }
    ActiveSupport::Notifications.subscribed(counter, "sql.active_record", &)
    count
  end
end

# Needs `create_token` and `create_body`. `other_body` is another valid body.
RSpec.shared_examples "a v5 idempotent create" do |operation_id, count:|
  let(:create_params) { {} }
  let(:other_body) { raise "define other_body" }

  before { skip "AI apps don't choose their keys" if V5Helpers.mcp? }

  def v5_create(body = create_body, key: "key-1")
    v5_request(Api::V5::OperationRegistry.fetch(v5_operation_id).id, path_params: create_params, body:, token: create_token, idempotency_key: key)
  end

  define_method(:v5_operation_id) { operation_id }

  it "does a repeated request once, and answers the same" do
    expect { v5_create }.to change(&count).by(1)
    first = response.body
    expect(response).to have_http_status(:created).or have_http_status(:ok)

    expect { v5_create }.not_to change(&count)
    expect(response.body).to eq(first)
    expect(response.headers["Idempotent-Replayed"]).to eq("true")
  end

  it "refuses the key for another request" do
    v5_create
    expect { v5_create(other_body) }.not_to change(&count)

    expect(response.status).to eq(400)
    expect(v5_body.dig(:error, :code)).to eq("idempotency_key_reused")
  end

  it "keeps nothing of a request that failed" do
    allow_any_instance_of(Api::V5::OperationRegistry.fetch(operation_id).controller).to receive(Api::V5::OperationRegistry.fetch(operation_id).action)
      .and_raise(Api::V5::Error.service_unavailable)
    v5_create

    expect(response).to have_http_status(:service_unavailable)
    expect(ApiIdempotencyKey.count).to eq(0)
  end

  if Api::V5::OperationRegistry.find(operation_id)&.idempotency == :required
    it "needs a key, and remembers it after the response is gone" do
      v5_create(key: false)
      expect(response).to be_v5_error(400, "idempotency_key_required", param: "Idempotency-Key")

      v5_create
      id = v5_body[:id]
      ApiIdempotencyKey.delete_all

      expect { v5_create }.not_to change(&count)
      expect(response).to have_http_status(:ok)
      expect(response.headers["Idempotent-Replayed"]).to eq("true")
      expect(v5_body[:id]).to eq(id)
    end
  end
end

# Needs `confirmed_user`, `confirmed_request` ({ path_params:, body: }) and a block
# for `count` or `state`: something that changes only when the request runs.
RSpec.shared_examples "a v5 confirmed operation" do |operation_id, state:|
  let(:confirmed_scopes) { Api::V5::OperationRegistry.fetch(operation_id).scopes }

  it "asks an AI app's user first, then runs once" do
    token = v5_token(confirmed_user, scopes: confirmed_scopes, mcp: true)
    before = instance_exec(&state)

    v5_request operation_id, **confirmed_request, token:, approve: false
    expect(response.status).to eq(403)
    expect(v5_body[:error]).to include(code: "confirmation_required", confirmation: include(:id, :url, :summary, :expires_at))
    expect(instance_exec(&state)).to eq(before)
    id = v5_body.dig(:error, :confirmation, :id)

    v5_request operation_id, **confirmed_request, token:, confirmation_id: id
    expect(v5_body.dig(:error, :code)).to eq("confirmation_pending")

    v5_approve(id)
    v5_request operation_id, **confirmed_request, token:, confirmation_id: id
    expect(response).to be_successful, response.body
    after = instance_exec(&state)
    expect(after).not_to eq(before)

    v5_request operation_id, **confirmed_request, token:, confirmation_id: id
    # The same answer again for a POST, or nothing left to do
    expect(response.successful? || %w[confirmation_used not_found invalid_state].include?(v5_body.dig(:error, :code))).to be(true), response.body
    expect(instance_exec(&state)).to eq(after)
  end

  it "runs at once for an app that isn't an AI app" do
    before = instance_exec(&state)
    v5_request operation_id, **confirmed_request, token: v5_token(confirmed_user, scopes: confirmed_scopes, mcp: false)

    expect(response).to be_successful, response.body
    expect(instance_exec(&state)).not_to eq(before)
  end
end

# Needs `limited_user`, `limited_request` and `limited_amount_cents`, what the
# request sends in USD cents.
RSpec.shared_examples "a v5 payment-limited operation" do |operation_id|
  let(:limited_scopes) { Api::V5::OperationRegistry.fetch(operation_id).scopes }

  it "refuses more than the token's limit, before asking anyone to approve it" do
    limit = limited_amount_cents - 1
    v5_request operation_id, **limited_request, token: v5_token(limited_user, scopes: limited_scopes, payment_limit_cents: limit, mcp: true)

    expect(response.status).to eq(403)
    expect(v5_body[:error]).to include(code: "payment_limit_exceeded", limit_cents: limit)
    expect(ApiConfirmation.count).to eq(0)
  end

  it "allows exactly the limit" do
    v5_request operation_id, **limited_request, token: v5_token(limited_user, scopes: limited_scopes, payment_limit_cents: limited_amount_cents, mcp: false)

    expect(response).to be_successful, response.body
  end
end

# The status a payment shows and the `status` filter say the same thing. Needs a
# block giving { "in_review" => [records] }, with every status the model has.
RSpec.shared_examples "an API payment" do |model, records:|
  it "filters by the same statuses it shows" do
    by_status = instance_exec(&records)
    expect(by_status.keys).to match_array(model.api_statuses.keys)

    by_status.each do |status, expected|
      expect(expected.map { |record| record.reload.api_status }.uniq).to eq([status])
      expect(model.api_status_in([status]).where(id: by_status.values.flatten.map(&:id))).to match_array(expected)
    end
  end
end
