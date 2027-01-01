# frozen_string_literal: true

require "rails_helper"

# Who can read what through the public v3 API. There is no signed-in user in
# v3: every rule is asked for nobody, so the only thing that decides is the
# org. Collections under an org 404 unless it's transparent; a single record
# 403s unless its org is transparent.
RSpec.describe "Api::V3 authorization", type: :request do
  include DonationSupport

  org_collections = %w[
    transactions card_charges donations transfers wire_transfers wise_transfers check_deposits
    reimbursed_expenses hcb_fees invoices ach_transfers checks cards
  ].freeze

  let_it_be(:transparent) { create(:event, is_public: true) }
  let_it_be(:private_org) { create(:event, is_public: false) }

  def hcb_code_on(event)
    create(:canonical_transaction).tap { create(:canonical_event_mapping, canonical_transaction: it, event:) }.reload.local_hcb_code
  end

  # Only the record's org matters here, so wires and ACH transfers skip their
  # validations. Card charges, wise transfers, check deposits, reimbursed
  # expenses, invoices and checks are left to the policy specs.
  records = {
    "hcb_fees"       => ->(event) { create(:bank_fee, event:) },
    "wire_transfers" => ->(event) { build(:wire, event:, ledger: event.ledger).tap { it.save!(validate: false) } },
    "transfers"      => ->(event) { create(:disbursement, event:) },
    "cards"          => ->(event) { create(:stripe_card, :with_stripe_id, event:) },
    "transactions"   => ->(event) { hcb_code_on(event) },
    "activities"     => ->(event) { PublicActivity::Activity.create!(key: "event.create", trackable: event, event_id: event.id) },
    "donations"      => ->(event) do
      stub_donation_payment_intent_creation
      create(:donation, event:, aasm_state: "deposited")
    end,
    "ach_transfers"  => ->(event) { build(:ach_transfer, event:, ledger: event.ledger, creator: create(:user)).tap { it.save!(validate: false) } },
  }.freeze

  describe "a transfer's source org" do
    {
      "a transparent org"                     => [{}, true],
      "a transparent org in demo mode"        => [{ demo_mode: true }, false],
      "a transparent org that isn't approved" => [{ aasm_state: "unapproved" }, false],
    }.each do |name, (attributes, named)|
      it "is #{named ? "named" : "left out"} for #{name}" do
        source = create(:event, is_public: true)
        transfer = create(:disbursement, event: transparent, source_event: source)
        source.update_columns(attributes) if attributes.any?

        get "/api/v3/transfers/#{transfer.public_id}"

        expect(response).to have_http_status(:ok)
        expect(response.parsed_body.key?("source_organization")).to be(named)
      end
    end
  end

  describe "an org's page and collections" do
    it "404s for a private org, by slug and by public id" do
      ["", *org_collections.map { "/#{it}" }].each do |suffix|
        [private_org.slug, private_org.public_id].each do |id|
          get "/api/v3/organizations/#{id}#{suffix}"
          expect(response).to have_http_status(:not_found), "#{suffix.presence || "the org"} by #{id}: HTTP #{response.status}"
        end
      end
    end

    it "answers for a transparent org, by slug and by public id" do
      get "/api/v3/organizations/#{transparent.public_id}"
      expect(response).to have_http_status(:ok)

      ["", *org_collections.map { "/#{it}" }].each do |suffix|
        get "/api/v3/organizations/#{transparent.slug}#{suffix}"
        expect(response).to have_http_status(:ok), "#{suffix.presence || "the org"}: HTTP #{response.status} #{response.body.first(200)}"
      end
    end

    it "404s for a transparent org in demo mode, by slug and by public id" do
      demo = create(:event, :demo_mode, is_public: true, is_indexable: true)

      ["", *org_collections.map { "/#{it}" }].each do |suffix|
        [demo.slug, demo.public_id].each do |id|
          get "/api/v3/organizations/#{id}#{suffix}"
          expect(response).to have_http_status(:not_found), "#{suffix.presence || "the org"} by #{id}: HTTP #{response.status}"
          expect(response.parsed_body).to eq("message" => "Organization not found.")
        end
      end
    end

    it "leaves private, demo and unlisted orgs out of the directory" do
      listed = create(:event, is_public: true, is_indexable: true)
      unlisted = create(:event, is_public: true, is_indexable: false)
      demo = create(:event, :demo_mode, is_public: true, is_indexable: true)
      private_org

      get "/api/v3/organizations", params: { per_page: 100 }

      ids = response.parsed_body.map { it["id"] }
      expect(ids).to include(listed.public_id)
      expect(ids).not_to include(unlisted.public_id, demo.public_id, private_org.public_id)
    end
  end

  describe "a single record" do
    records.each do |path, build_record|
      it "#{path}: 403s on a private org" do
        record = instance_exec(private_org, &build_record)

        get "/api/v3/#{path}/#{record.public_id}"

        expect(response).to have_http_status(:forbidden)
        expect(response.parsed_body).to eq("message" => "Not authorized.")
      end

      it "#{path}: 403s on a transparent org in demo mode" do
        # Switched after the record exists: some can't be created on a demo org.
        demo = create(:event, is_public: true, is_indexable: true)
        record = instance_exec(demo, &build_record)
        demo.update_columns(demo_mode: true)

        get "/api/v3/#{path}/#{record.public_id}"

        expect(response).to have_http_status(:forbidden)
      end

      it "#{path}: answers on a transparent org" do
        record = instance_exec(transparent, &build_record)

        get "/api/v3/#{path}/#{record.public_id}"

        expect(response).to have_http_status(:ok), "HTTP #{response.status} #{response.body.first(300)}"
        expect(response.parsed_body["id"]).to eq(record.public_id)
      end
    end

    it "donations: 403s while pending, even on a transparent org" do
      stub_donation_payment_intent_creation
      donation = create(:donation, event: transparent)
      expect(donation).to be_pending

      get "/api/v3/donations/#{donation.public_id}"

      expect(response).to have_http_status(:forbidden)
    end

    it "activities: 403s for a transparent org that isn't listed" do
      unlisted = create(:event, is_public: true, is_indexable: false)
      activity = instance_exec(unlisted, &records.fetch("activities"))

      get "/api/v3/activities/#{activity.public_id}"

      expect(response).to have_http_status(:forbidden)
    end

    it "activities: 403s when a transparent org sends to a private one" do
      activity = PublicActivity::Activity.create!(key: "test.activity", trackable: transparent, event_id: transparent.id, recipient: private_org)

      get "/api/v3/activities/#{activity.public_id}"

      expect(response).to have_http_status(:forbidden)
    end
  end
end
