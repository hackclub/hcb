# frozen_string_literal: true

require "rails_helper"

# On the fixtures resource (see spec/support/api/v5/fixture_resource.rb).
RSpec.describe "v5 request validation", type: :request do
  let(:body) { { organization_id: "org_1", name: "new", amount_cents: 10_00 } }

  # The parameters the action was given
  let(:controller) { Api::V5::FixturesController }
  let(:token) { v5_token(create(:user), scopes: "tags:write") }

  def create_fixture(body: self.body, **changes)
    body = body.merge(changes) unless body.is_a?(String)
    v5_request("fixtures.create", body:, token:)
  end

  describe "the body" do
    it "reaches the action with symbol keys, and tells null from not sent" do
      create_fixture(note: nil, lines: [{ cents: 1 }])

      expect(response).to have_http_status(:created)
      expect(controller.received).to eq(body.merge(note: nil, lines: [{ cents: 1 }]))
    end

    it "names the parameter and what's wrong with it" do
      {
        { colour: "red" }                         => %w[colour unknown],
        { name: "" }                              => %w[name too_short],
        { name: "a" * 21 }                        => %w[name too_long],
        { name: 5 }                               => %w[name invalid],
        { amount_cents: 0 }                       => %w[amount_cents out_of_range],
        { lines: [{ cents: 1 }, { cents: "2" }] } => %w[lines[1].cents invalid],
        { lines: [{}] }                           => %w[lines[0].cents missing],
        { name: "a\u0000b" }                      => %w[name invalid],
        { amount_cents: 2**64 }                   => %w[amount_cents out_of_range],
      }.each do |changes, (param, code)|
        create_fixture(other: 1, **changes)

        expect(response).to have_http_status(:bad_request)
        expect(v5_body.dig(:error, :errors)).to include(include(param:, code:)), changes.inspect
      end
    end

    it "leaves `errors` out when one parameter is at fault" do
      create_fixture(body: body.except(:name))

      expect(response).to be_v5_error(400, "invalid_request", param: "name")
      expect(v5_body[:error]).not_to have_key(:errors)
    end

    it "must be a JSON object" do
      ["{", "[]", "\"a\"", "{\"a\":\"\xff\"}"].each do |bad|
        create_fixture(body: bad)
        expect(response).to be_v5_error(400, "invalid_request")
      end
    end

    it "must be sent as JSON, and be at most 1 MB" do
      v5_request("fixtures.create", body: "a=b", token:, headers: { "Content-Type" => "application/x-www-form-urlencoded" })
      expect(response).to be_v5_error(415, "invalid_request")

      create_fixture(name: "a" * 1.megabyte)
      expect(response).to be_v5_error(413, "invalid_request")
    end
  end

  describe "the query" do
    it "is read as the types it's documented with" do
      v5_request("fixtures.list", query: { names: %w[one two], archived: false, minimum_cents: 5, limit: 10 })

      expect(controller.received).to eq(names: %w[one two], archived: false, minimum_cents: 5, limit: 10)
    end

    it "is refused when a value isn't of its type, or isn't a parameter" do
      { archived: "yes", minimum_cents: "5.5", limit: 101, sort_order: "up", nope: "1", expand: "parent" }.each do |name, value|
        v5_request("fixtures.list", query: { name => value })
        expect(response).to be_v5_error(400, "invalid_request", param: name.to_s)
      end
    end

    it "is refused when it isn't valid text" do
      get "/api/v5/fixtures?names=%ff"

      expect(response).to be_v5_error(400, "invalid_request")
    end

    it "only expands a documented relation to something the API has" do
      v5_request("fixtures.retrieve", path_params: { id: "fix_1" }, query: { expand: "parent" })
      expect(controller.received).to eq(expand: ["parent"])

      %w[name organization parent,nope].each do |names|
        v5_request("fixtures.retrieve", path_params: { id: "fix_1" }, query: { expand: names })
        expect(response).to be_v5_error(400, "invalid_request", param: "expand")
      end
    end
  end

  it "has no PUT, and answers a wrong method with a 404" do
    put "/api/v5/fixtures/fix_1"
    expect(response).to be_v5_error(404, "not_found")
    delete "/api/v5/fixtures/fix_1"
    expect(response).to be_v5_error(404, "not_found")
  end

  it "fails a spec whose response has a field nobody documented" do
    allow_any_instance_of(Api::V5::FixturesController).to receive(:fixture).and_return({ id: "fix_1", surprise: 1 })

    expect { create_fixture }.to raise_error(/surprise isn't a parameter/)
  end
end
