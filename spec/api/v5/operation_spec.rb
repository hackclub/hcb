# frozen_string_literal: true

require "rails_helper"

RSpec.describe Api::V5::Operation do
  def declare(id = "tags.create", method: "POST", path_template: "/api/v5/tags", scope: "tags:write", **options)
    options[:confirmation] ||= :none unless method == "GET" || options.key?(:confirmation)

    Api::V5::Operation.new(Api::V5::ApplicationController, id.split(".").last, id, scope:, **options).apply_route!(method:, path_template:)
  end

  def read(**) = declare("tags.retrieve", method: "GET", path_template: "/api/v5/tags/{id}", scope: "tags:read", **)
  def pay(**) = declare("transfers.create", scope: "transfers:write", **{ confirmation: :required, idempotency: :required, idempotency_resource: "Disbursement", payment_amount: :amount }, **)

  it "fills in what isn't declared" do
    expect(declare).to have_attributes(idempotency: :optional, rate: :write, rule: :create?, permission: false, mcp?: true, organization: :required)
    expect(read).to have_attributes(idempotency: :none, rate: :read, rule: :api_show?, permission: false)
    expect(declare("tags.list", method: "GET", scope: "tags:read", paginated: true)).to have_attributes(rate: :list)
    expect(declare("tags.update", method: "PATCH", path_template: "/api/v5/tags/{id}", rule: :update?)).to have_attributes(idempotency: :none, permission: :update)
    expect(pay).to have_attributes(rate: :money, confirmed?: true)
  end

  it "keeps a secret first-party, unconfirmed and out of the idempotency store" do
    expect(declare(secret: true, confirmation: nil)).to have_attributes(first_party?: true, mcp?: false, confirmation: :none, idempotency: :none, rate: :write)
    expect { declare(secret: true, idempotency: :optional) }.to raise_error(ArgumentError)
    expect { declare(secret: true, rate: :read) }.to raise_error(ArgumentError)
  end

  it "refuses a declaration that can't be right" do
    {
      "an unregistered scope"          => -> { declare(scope: "nope:write") },
      "no scope"                       => -> { declare(scope: :none) },
      "an unknown option"              => -> { declare(nope: true) },
      "an unregistered expand scope"   => -> { read(expand: { user: "nope:read" }) },
      "another second scope"           => -> { declare(also_requires: "cards:read") },
      "an optional organization"       => -> { declare(organization: :optional) },
      "a lambda as the state"          => -> { declare(state: ->(tag) { tag }) },
      "a state that isn't a predicate" => -> { declare(state: :archived) },
      "a list of rules"                => -> { declare(rule: [:create?]) },
      "no reason for leaving out MCP"  => -> { declare(mcp: false) },
      "no confirmation on a write"     => -> { declare(confirmation: nil) },
      "no rule on a member write"      => -> { declare("tags.update", method: "PATCH", path_template: "/api/v5/tags/{id}") },
      "an anonymous write"             => -> { declare(anonymous: true) },
      "a paginated write"              => -> { declare(paginated: true) },
      "a confirmed read"               => -> { read(confirmation: :none) },
      "a secret read"                  => -> { read(secret: true) },
      "an idempotent PATCH"            => -> { declare(method: "PATCH", idempotency: :optional) },
      "an unconfirmed payment"         => -> { pay(confirmation: :none) },
      "a payment that stores no key"   => -> { pay(idempotency_resource: nil) },
      "a payment with no amount"       => -> { pay(payment_amount: nil) },
      "a payment at another rate"      => -> { pay(rate: :write) },
    }.each do |mistake, declaration|
      expect(&declaration).to raise_error(ArgumentError), mistake
    end
  end

  describe Api::V5::OperationRegistry do
    it "joins each declaration with its route" do
      expect(described_class.fetch("fixtures.archive")).to have_attributes(method: "POST", path_template: "/api/v5/fixtures/{id}/archive")
      expect(described_class.for("api/v5/fixtures", "index").id).to eq("fixtures.list")
    end

    it "knows what can be done to an object, and whether anyone can read it" do
      expect(described_class.member_operations_for("fixture").map(&:id)).to eq(["fixtures.archive"])
      expect(described_class.anonymous_retrieve?("fixture")).to be(true)
      expect(described_class.anonymous_retrieve?("card")).to be(false)
    end

    it "treats the caller's own user and token as single records" do
      member = ->(id) { declare(id, path_template: "/api/v5/#{id.split(".").first}", scope: id.start_with?("token") ? :none : "users:write", rule: :update?).member? }

      expect(member.call("user.update")).to be(true)
      expect(member.call("token.revoke")).to be(true)
      expect(member.call("tags.create")).to be(false)
    end

    it "stops the app from starting when a route and a declaration don't match" do
      operations = Api::V5::FixturesController.operations
      allow(Api::V5::FixturesController).to receive(:operations).and_return(operations.except(:show))
      described_class.reset!
      expect { described_class.all }.to raise_error(described_class::Mismatch, "GET /api/v5/fixtures/{id} has no operation")

      extra = Api::V5::Operation.new(Api::V5::FixturesController, :destroy, "fixtures.delete", scope: "tags:write", confirmation: :none)
      allow(Api::V5::FixturesController).to receive(:operations).and_return(operations.merge(destroy: extra))
      described_class.reset!
      expect { described_class.all }.to raise_error(described_class::Mismatch, "fixtures.delete has no route")
    ensure
      RSpec::Mocks.space.proxy_for(Api::V5::FixturesController).reset
      described_class.reset!
    end
  end

  describe "the registry of public names" do
    let(:registry) { YAML.safe_load_file(Rails.root.join("openapi/v5/registry.yml")) }

    it "has every name once" do
      counts = registry.slice("prefixes", "objects", "scopes", "platform_scopes", "error_codes", "entry_codes", "event_types", "rate_classes").transform_values(&:size)

      expect(counts).to eq("prefixes" => 62, "objects" => 84, "scopes" => 29, "platform_scopes" => 4, "error_codes" => 33, "entry_codes" => 7, "event_types" => 103, "rate_classes" => 6)
      expect(registry["event_types"]).to eq(registry["event_types"].uniq)
    end

    it "agrees with itself and with the code" do
      resources = registry["scopes"].keys
      expect(registry["objects"].values.pluck("scope").compact.uniq - resources).to be_empty
      expect(registry["prefixes"].values.pluck("object").compact - registry["objects"].keys - %w[bank_fee fee_revenue]).to be_empty
      expect(registry["event_types"].map { it.split(".").first }.uniq - registry["objects"].keys).to be_empty
      expect(registry["rate_classes"]).to eq(described_class::RATES.map(&:to_s))
      expect(registry["entry_codes"]).to match_array((Api::V5::SchemaValidator::CODES.values + Api::V5::Error::ENTRY_CODES.values + %w[missing invalid unknown]).uniq)
    end
  end
end
