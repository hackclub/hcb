# frozen_string_literal: true

require "rails_helper"

RSpec.describe Api::V4::PayeesController do
  render_views

  let_it_be(:user) { create(:user) }
  let_it_be(:event) { create(:event, organizers: [user]) }

  before do
    Flipper.enable(:payments_contractors_refresh_2026_06_26, event)
    allow(PaymentMailer).to receive(:with).and_return(double.as_null_object)
    request.accept = "application/json" # the routes' default, which controller specs skip
    authenticate
  end

  def authenticate(as: user, scopes: "read write")
    request.headers["Authorization"] = "Bearer #{create(:api_token, user: as, scopes:).plaintext_token}"
  end

  def managed_payee(**attributes)
    legal_entity = create(:legal_entity, :person, managing_event: event)
    create(:legal_entity_payout_method_ach, legal_entity:, default: true)
    create(:payee, event:, legal_entity:, **attributes)
  end

  describe "#index" do
    it "lists the organization's payees a page at a time, without archived ones" do
      older, newer = Array.new(2) { create(:payee, event:) }
      create(:payee, event:, archived_at: Time.current)
      create(:payee)

      get(:index, params: { organization_id: event.public_id, limit: 1 })

      expect(response).to have_http_status(:ok), response.body
      expect(response.parsed_body).to include("total_count" => 2, "has_more" => true)
      expect(response.parsed_body["data"].pluck("id")).to eq([newer.public_id])

      get(:index, params: { organization_id: event.public_id, limit: 1, after: newer.public_id })

      expect(response.parsed_body["data"].pluck("id")).to eq([older.public_id])
    end

    it "keeps paging from a payee who has since been archived" do
      older, newer = Array.new(2) { create(:payee, event:) }
      newer.archive!

      get(:index, params: { organization_id: event.public_id, after: newer.public_id })

      expect(response).to have_http_status(:ok), response.body
      expect(response.parsed_body["data"].pluck("id")).to eq([older.public_id])
    end

    it "answers a limit of zero with an empty page, and refuses a negative one" do
      create(:payee, event:)

      get(:index, params: { organization_id: event.public_id, limit: 0 })
      expect(response).to have_http_status(:ok), response.body
      expect(response.parsed_body).to include("total_count" => 1, "has_more" => true, "data" => [])

      [-1, -5].each do |limit|
        get(:index, params: { organization_id: event.public_id, limit: })

        expect(response).to have_http_status(:bad_request), response.body
        expect(response.parsed_body["messages"]).to eq(["Limit can't be negative. '#{limit}' is invalid."])
      end
    end

    it "searches by name, and finds duplicates by exact email" do
      orpheus = create(:payee, event:, display_name: "Orpheus", email: "orpheus@hackclub.com")
      create(:payee, event:, display_name: "Heidi", email: "heidi@hackclub.com")

      get(:index, params: { organization_id: event.public_id, q: "orph" })
      expect(response).to have_http_status(:ok), response.body
      expect(response.parsed_body).to include("total_count" => 1)
      expect(response.parsed_body["data"].pluck("id")).to eq([orpheus.public_id])

      get(:index, params: { organization_id: event.public_id, email: " ORPHEUS@hackclub.com" })
      expect(response.parsed_body["data"].pluck("id")).to eq([orpheus.public_id])

      get(:index, params: { organization_id: event.public_id, email: "orpheus" })
      expect(response.parsed_body["data"]).to eq([])
    end
  end

  describe "#show" do
    it "shows a managed payee's saved payout method, masked" do
      payee = managed_payee(display_name: "Orpheus")

      get(:show, params: { id: payee.public_id })

      expect(response).to have_http_status(:ok), response.body
      expect(response.parsed_body).to include(
        "id"              => payee.public_id,
        "object"          => "payee",
        "name"            => "Orpheus",
        "email"           => payee.email,
        "managed"         => true,
        "entity_type"     => "person",
        "payout_method"   => { "type" => "ach_transfer", "summary" => "Account ••••6789" },
        "organization_id" => event.public_id
      )
    end

    it "doesn't show a payout method the recipient entered" do
      legal_entity = create(:legal_entity)
      create(:legal_entity_payout_method_ach, legal_entity:, default: true)

      get(:show, params: { id: create(:payee, event:, legal_entity:).public_id })

      expect(response.parsed_body).to include("managed" => false, "entity_type" => nil, "payout_method" => nil)
    end
  end

  describe "#create" do
    def create_payee(**attributes)
      post(:create, params: { organization_id: event.public_id, payee: { name: "Orpheus", email: "orpheus@hackclub.com", **attributes } }, as: :json)
    end

    it "adds a payee who will enter their own details" do
      expect { create_payee }.not_to change(LegalEntity, :count)

      expect(response).to have_http_status(:created), response.body
      payee = event.payees.sole
      expect(payee).to have_attributes(display_name: "Orpheus", email: "orpheus@hackclub.com", legal_entity: nil)
      expect(response.parsed_body).to include("id" => payee.public_id, "managed" => false)
    end

    it "adds a payee the organization manages" do
      create_payee(managed: true, entity_type: "business")

      expect(response).to have_http_status(:created), response.body
      expect(event.payees.sole.legal_entity).to have_attributes(managing_event: event, entity_type: "business", name: "Orpheus")
      expect(response.parsed_body).to include("managed" => true, "entity_type" => "business", "payout_method" => nil)
    end

    it "refuses a managed payee without a valid entity type" do
      [nil, "alien"].each do |entity_type|
        expect { create_payee(managed: true, entity_type:) }.to change(Payee, :count).by(0).and change(LegalEntity, :count).by(0)

        expect(response).to have_http_status(:bad_request)
        expect(response.parsed_body["messages"]).to eq(["A managed payee needs an entity_type, one of: person, business, corporation."])
      end
    end

    it "refuses a blank name or an invalid email, and leaves no legal entity behind" do
      expect { create_payee(name: "") }.not_to change(Payee, :count)
      expect(response.parsed_body["messages"]).to eq(["Name can't be blank"])

      expect { create_payee(email: "nope", managed: true, entity_type: "person") }.to change(Payee, :count).by(0).and change(LegalEntity, :count).by(0)
      expect(response).to have_http_status(:bad_request)
      expect(response.parsed_body["messages"]).to eq(["Email is invalid"])
    end

    it "refuses a payee with no name or no email, and leaves no legal entity behind" do
      [{ name: nil }, { email: nil }, { name: nil, managed: true, entity_type: "person" }].each do |missing|
        expect do
          post(:create, params: { organization_id: event.public_id, payee: { name: "Orpheus", email: "orpheus@hackclub.com" }.merge(missing).compact }, as: :json)
        end.to change(Payee, :count).by(0).and change(LegalEntity, :count).by(0)

        expect(response).to have_http_status(:bad_request), response.body
        expect(response.parsed_body["messages"]).to eq([missing.key?(:email) ? "Email can't be blank" : "Name can't be blank"])
      end
    end

    it "refuses a frozen organization" do
      event.update!(financially_frozen: true)

      expect { create_payee }.not_to change(Payee, :count)
      expect(response).to have_http_status(:forbidden)
    end

    it "refuses a payee that isn't an object" do
      expect { post(:create, params: { organization_id: event.public_id, payee: "Orpheus" }) }.not_to change(Payee, :count)

      expect(response).to have_http_status(:bad_request)
      expect(response.parsed_body).to eq("error" => "invalid_operation", "messages" => ["param is missing or the value is empty or invalid: payee"])
    end
  end

  describe "#update" do
    it "updates the name and email" do
      payee = create(:payee, event:, legal_entity: nil)

      patch(:update, params: { id: payee.public_id, payee: { name: "Heidi", email: "heidi@hackclub.com" } }, as: :json)

      expect(response).to have_http_status(:ok), response.body
      expect(response.parsed_body).to include("name" => "Heidi", "email" => "heidi@hackclub.com")
      expect(payee.reload).to have_attributes(display_name: "Heidi", email: "heidi@hackclub.com")
    end

    it "can't change the email of a recipient who has onboarded" do
      payee = create(:payee, event:)

      patch(:update, params: { id: payee.public_id, payee: { email: "heidi@hackclub.com" } }, as: :json)

      expect(response).to have_http_status(:bad_request)
      expect(response.parsed_body["messages"]).to eq(["Email cannot change once a legal entity has been assigned"])
    end

    it "won't move a waiting payment above the sudo mode threshold to another email" do
      payee = create(:payee, event:, legal_entity: nil, display_name: "Orpheus", email: "orpheus@hackclub.com")
      payment = create(:payment, payee:, amount_cents: 500_01)

      patch(:update, params: { id: payee.public_id, payee: { name: "Heidi", email: "heidi@hackclub.com" } }, as: :json)

      expect(response).to have_http_status(:bad_request)
      expect(response.parsed_body["messages"]).to eq(["This recipient's email can't be changed via API while a payment to them above the sudo mode threshold of $500.00 is waiting to be sent."])
      expect(payee.reload).to have_attributes(email: "orpheus@hackclub.com", display_name: "Orpheus")

      # The name alone is fine, and so is the email once nothing above the threshold is waiting.
      patch(:update, params: { id: payee.public_id, payee: { name: "Heidi" } }, as: :json)
      expect(response).to have_http_status(:ok), response.body

      payment.update!(amount_cents: 500_00)
      patch(:update, params: { id: payee.public_id, payee: { email: "heidi@hackclub.com" } }, as: :json)
      expect(response).to have_http_status(:ok), response.body
      expect(payee.reload.email).to eq("heidi@hackclub.com")
    end

    it "can't find an archived payee" do
      payee = create(:payee, event:, archived_at: Time.current)

      patch(:update, params: { id: payee.public_id, payee: { name: "Heidi" } }, as: :json)

      expect(response).to have_http_status(:not_found)
    end

    it "refuses an update with none of a payee's fields" do
      payee = create(:payee, event:)

      patch(:update, params: { id: payee.public_id, payee: { nickname: "Heidi" } }, as: :json)

      expect(response).to have_http_status(:bad_request)
      expect(response.parsed_body["error"]).to eq("invalid_operation")
    end

    it "doesn't tell another organization's user whether a payee is archived" do
      authenticate(as: create(:user))

      [create(:payee, event:), create(:payee, event:, archived_at: Time.current)].each do |payee|
        patch(:update, params: { id: payee.public_id, payee: { name: "Heidi" } }, as: :json)
        expect(response).to have_http_status(:forbidden)

        post(:archive, params: { id: payee.public_id })
        expect(response).to have_http_status(:forbidden)
      end
    end
  end

  describe "#archive" do
    it "archives the payee, who can still be shown" do
      payee = create(:payee, event:)

      post(:archive, params: { id: payee.public_id })
      expect(response).to have_http_status(:ok), response.body
      expect(response.parsed_body["archived_at"]).to be_present

      get(:show, params: { id: payee.public_id })
      expect(response).to have_http_status(:ok)
    end

    it "can't find a payee who is already archived" do
      payee = create(:payee, event:, archived_at: 1.day.ago)

      post(:archive, params: { id: payee.public_id })

      expect(response).to have_http_status(:not_found)
      expect(payee.reload.archived_at).to be < 1.hour.ago
    end
  end

  describe "restricted tokens" do
    let(:payee) { create(:payee, event:) }

    it "reads with payees:read only" do
      authenticate(scopes: "restricted payees:read")

      get(:show, params: { id: payee.public_id })
      expect(response).to have_http_status(:ok)
      get(:index, params: { organization_id: event.public_id })
      expect(response).to have_http_status(:ok)
      post(:create, params: { organization_id: event.public_id, payee: { name: "Heidi", email: "heidi@hackclub.com" } })
      expect(response).to have_http_status(:forbidden)
      patch(:update, params: { id: payee.public_id, payee: { name: "Heidi" } })
      expect(response).to have_http_status(:forbidden)
      post(:archive, params: { id: payee.public_id })
      expect(response).to have_http_status(:forbidden)
    end

    it "writes with payees:write only" do
      authenticate(scopes: "restricted payees:write")

      get(:show, params: { id: payee.public_id })
      expect(response).to have_http_status(:forbidden)
      post(:archive, params: { id: payee.public_id })
      expect(response).to have_http_status(:ok)
    end
  end
end
