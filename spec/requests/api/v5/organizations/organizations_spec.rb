# frozen_string_literal: true

require "rails_helper"

RSpec.describe "v5 organizations", type: :request do
  let_it_be(:event) { create(:event, :with_positive_balance, name: "Lion City Hacks", is_public: false) }
  let_it_be(:user) { create(:user) }
  before_all { create(:organizer_position, user:, event:, role: :manager) }

  let(:token) { v5_token(user, scopes: "organizations:write uploads:write") }

  # The role tables below have organizations of their own
  before { @others = Event.where.not(id: event.id).map(&:public_id) }

  def retrieve(organization = event, token: self.token) = v5_request("organizations.retrieve", path_params: { id: organization.public_id }, token:) && v5_body
  def list(token: self.token, **query) = v5_request("organizations.list", query: { limit: 100, **query }, token:) && v5_ids - @others
  def upload(type: "image/png", file: "receipt.png") = ApiUpload.new(api_authorization: ApiAuthorization.last, user:, filename: file, content_type: type, byte_size: file_fixture(file).size, status: :ready).tap { |upload| upload.file.attach(io: file_fixture(file).open, filename: file); upload.save! }

  describe "organizations.list" do
    v5_role_matrix("organizations.list", allowed: :anyone, outcomes: { signed_out: :allowed }) { |token, *| v5_request "organizations.list", token: }

    it_behaves_like "a v5 list", "organizations.list" do
      let(:list_token) { token }
      let(:list_query) { { user_id: "me" } }
      # The balance takes eight queries, what it can use five
      let(:list_queries_per_item) { 13 }
      def create_list_item(_index) = create(:organizer_position, user:, event: create(:event)).event
    end

    it "is your own and the directory, and only the directory without a token" do
      listed = create(:event, is_public: true, is_indexable: true)
      unlisted = create(:event, is_public: true, is_indexable: false)
      create(:event, is_public: true, is_indexable: true, demo_mode: true)
      create(:event, is_public: true, is_indexable: true, hidden_at: Time.current)

      expect(list).to contain_exactly(event.public_id, listed.public_id)
      expect(list(token: nil)).to eq([listed.public_id])
      expect(list(user_id: "me")).to eq([event.public_id])
      expect(list(slug: unlisted.slug.upcase)).to eq([unlisted.public_id])
      expect(retrieve(unlisted)).to include(name: unlisted.name)
    end

    it "finds former slugs, and nothing for an unknown one" do
      old = event.slug
      event.update!(slug: "something-new")
      expect(list(slug: old)).to eq([event.public_id])
      expect(list(slug: "nope")).to eq([])
      expect(list(slug: old, token: nil)).to eq([])
    end

    it "filters" do
      hackathon = create(:event, is_public: true, is_indexable: true, name: "Other")
      hackathon.event_tags << EventTag.find_or_create_by!(name: EventTag::Tags::HACKATHON)

      expect(list(search: "lion")).to eq([event.public_id])
      expect(list(category: "hackathon")).to eq([hackathon.public_id])
      expect(list(category: "nonprofit")).to eq([event.public_id])
      expect(list(transparent: true)).to eq([hackathon.public_id])
      expect(list(role: "manager")).to eq([event.public_id])
      expect(list(role: "reader,member")).to eq([])
      event.update!(hidden_at: Time.current)
      expect(list(hidden: true)).to eq([event.public_id])
      expect(list(hidden: false)).to eq([hackathon.public_id])
    end

    it "finds where a transfer can go" do
      open = create(:event, is_public: true)
      create(:event, is_public: false)
      create(:event, is_public: true, financially_frozen: true)
      expect(list(transfer_destination: true)).to contain_exactly(event.public_id, open.public_id)

      v5_request("organizations.list", query: { transfer_destination: true, user_id: "me" }, token:)
      expect(response).to be_v5_error(400, "invalid_request", param: "transfer_destination")
    end

    it "lists what's under an organization" do
      hidden = create(:event, parent: event, is_public: false)
      visible = create(:event, parent: event, is_public: true)
      tag = create(:event_scoped_tag, parent_event: event)
      visible.event_scoped_tags_events.create!(event_scoped_tag: tag)

      expect(list(parent_id: event.public_id)).to contain_exactly(hidden.public_id, visible.public_id)
      expect(list(parent_id: event.public_id, scoped_tag_id: tag.public_id)).to eq([visible.public_id])
      v5_request "organizations.list", query: { parent_id: event.public_id }
      expect(response).to be_v5_error(404, "not_found", param: "parent_id")

      event.update!(is_public: true)
      expect(list(token: nil, parent_id: event.public_id)).to eq([visible.public_id])
    end

    it "refuses filters about the caller without a token, and about others" do
      v5_request "organizations.list", query: { user_id: "me" }
      expect(response).to be_v5_error(400, "invalid_request", param: "user_id")
      v5_request("organizations.list", query: { user_id: create(:user).public_id }, token:)
      expect(response).to be_v5_error(404, "not_found", param: "user_id")
    end

    it "is limited to the token's organizations" do
      other = create(:event, is_public: false)
      create(:organizer_position, user:, event: other)
      limited = v5_token(user, scopes: "organizations:read", organizations: [other])
      expect(list(user_id: "me", token: limited)).to eq([other.public_id])
      event.update!(is_public: true)
      expect(retrieve(event, token: limited)).not_to include(:role, :features)
    end
  end

  describe "organizations.retrieve" do
    v5_role_matrix("organizations.retrieve", allowed: :reader) { |token, event| v5_request "organizations.retrieve", path_params: { id: event.public_id }, token: }
    v5_role_matrix("organizations.retrieve", allowed: :reader, public: true) { |token, event| v5_request "organizations.retrieve", path_params: { id: event.public_id }, token: }

    it "shows the public a fixed set of fields" do
      event.update!(is_public: true, parent: create(:event, is_public: false))
      fields = %i[background_image balance_cents category created_at demo_mode donation_header_image donation_page_url frozen id logo name object public_message slug transparent web_url website]
      expect(retrieve(token: nil).keys).to match_array(fields)
      event.parent.update!(is_public: true)
      expect(retrieve(token: nil).keys).to match_array(fields + %i[parent_id scoped_tag_ids])
    end

    it "isn't public in demo mode" do
      event.update!(is_public: true, demo_mode: true)
      v5_request "organizations.retrieve", path_params: { id: event.public_id }
      expect(response).to be_v5_error(404, "not_found")
    end

    it "shows its team everything" do
      expect(retrieve).to include(role: "manager", role_inherited: false, balance_cents: event.balance_available_v2_cents, fee_rate: event.revenue_fee.to_s)
      expect(v5_body[:features].size).to eq(16)
      expect(v5_body[:permissions]).to include(update: true, enable_transparency: true, disable_transparency: false, view_team_fields: true, create_sub_organization: false)
    end

    it "works out the same roles as the website" do
      parent = create(:event)
      event.update!(parent:)
      people = %i[reader member manager].flat_map { |role| [create(:organizer_position, event:, role:), create(:organizer_position, event: parent, role:)] }.map(&:user)
      people.each do |person|
        role = Api::V5::OrganizationRoles.for(person, [event])[event.id]
        Authz::Membership::ROLES.each_with_index do |name, rank|
          expect(Authz::Membership::ROLES.index(role.name) >= rank).to eq(Authz::Membership.role_at_least?(person, event, name))
        end
      end
    end

    it "expands the parent, one level" do
      event.update!(parent: create(:event, is_public: true, parent: create(:event, is_public: true)))
      v5_request("organizations.retrieve", path_params: { id: event.public_id }, query: { expand: "parent" }, token:)
      expect(v5_body[:parent]).to include(id: event.parent.public_id, object: "organization")
      expect(v5_body[:parent]).not_to include(:parent)
    end
  end

  describe "organizations.create" do
    let(:body) { { parent_id: event.public_id, name: "Chapter", organizer_email: "ana@example.com" } }

    before do
      event.config.update!(subevent_plan: Event::Plan::Standard.name)
      allow_any_instance_of(OrganizerPositionInvite).to receive(:send_contract)
    end

    v5_role_matrix("organizations.create", allowed: :manager) do |token, event|
      event.config.update!(subevent_plan: Event::Plan::Standard.name)
      v5_request "organizations.create", body: body.merge(parent_id: event.public_id), token:
    end

    it_behaves_like "a v5 idempotent create", "organizations.create", count: -> { Event.count } do
      let(:create_token) { token }
      let(:create_body) { body }
      let(:other_body) { body.merge(name: "Other") }
    end

    it_behaves_like "a v5 confirmed operation", "organizations.create", state: -> { Event.count } do
      let(:confirmed_user) { user }
      let(:confirmed_request) { { body: } }
    end

    it "creates it, invites its organizer and applies tags" do
      tag = create(:event_scoped_tag, parent_event: event)
      expect { v5_request "organizations.create", body: body.merge(scoped_tag_ids: [tag.public_id]), token: }.to emit_v5_event("organization.created")
      expect(v5_body).to include(parent_id: event.public_id, role: "manager", role_inherited: true, frozen: true, scoped_tag_ids: [tag.public_id])
      expect(Event.find_by_public_id(v5_body[:id]).organizer_position_invites.sole.user.email).to eq("ana@example.com")
    end

    it "lets members too when that's on, and refuses demo organizations, other tags and bad addresses" do
      OrganizerPosition.find_by(user:, event:).update!(role: :member)
      v5_request("organizations.create", body:, token:)
      expect(response).to be_v5_error(403, "not_authorized")
      Flipper.enable(:member_subevent_creation, event)
      v5_request("organizations.create", body: body.merge(organizer_email: "nope"), token:)
      expect(response).to be_v5_error(422, "validation_failed", param: "organizer_email")
      v5_request("organizations.create", body: body.merge(scoped_tag_ids: [create(:event_scoped_tag, parent_event: create(:event)).public_id]), token:)
      expect(response).to be_v5_error(404, "not_found", param: "scoped_tag_ids")
      event.update!(demo_mode: true)
      v5_request("organizations.create", body:, token:)
      expect(response).to be_v5_error(422, "organization_frozen")
    end
  end

  describe "organizations.update" do
    v5_role_matrix("organizations.update", allowed: :manager) { |token, event| v5_request "organizations.update", path_params: { id: event.public_id }, body: { short_name: "X" }, token: }
    v5_role_matrix("organizations.update", allowed: :manager, public: true) { |token, event| v5_request "organizations.update", path_params: { id: event.public_id }, body: { short_name: "X" }, token: }

    def update(**body) = v5_request("organizations.update", path_params: { id: event.public_id }, body:, token:)

    it "changes each field, and says so once" do
      changes = { short_name: "LCH", description: "Hi", website: "https://example.com", address: "1 Road", contact_email: "a@example.com", public_message: "Hello", monthly_announcement: true }
      expect { update(**changes) }.to change { ApiEvent.where(event_type: "organization.updated").count }.by_at_least(1)
      expect(v5_body).to include(changes)
      expect { update(**changes) }.not_to emit_v5_event("organization.updated")
      update(**changes.except(:monthly_announcement).transform_values { nil })
      expect(v5_body).to include(short_name: nil, description: nil, website: nil, address: nil, contact_email: nil, public_message: nil)
    end

    it "checks the slug" do
      other = create(:event)
      update(slug: "Lion City Hacks 2!")
      expect(v5_body[:slug]).to eq("lion-city-hacks-2")
      ["!!", "123", "admin"].each do |slug|
        update(slug:)
        expect(response).to be_v5_error(422, "validation_failed", param: "slug")
      end
      update(slug: other.slug)
      expect(response).to be_v5_error(422, "validation_failed", param: "slug")
    end

    it "refuses listing a private organization, and fields that can't change" do
      update(indexable: true)
      expect(response).to be_v5_error(422, "validation_failed", param: "indexable")
      update(name: "New")
      expect(response).to be_v5_error(400, "invalid_request", param: "name")
    end

    it "sets and removes pictures" do
      token
      expect { update(logo_upload_id: upload.public_id, background_image_upload_id: upload.public_id) }.to emit_v5_event("organization.updated")
      expect(v5_body[:logo]).to include(filename: "receipt.png", content_type: "image/png")
      expect { update(logo_upload_id: nil) }.to emit_v5_event("organization.updated")
      expect(v5_body).to include(logo: nil, background_image: a_kind_of(Hash))

      used = ApiUpload.first
      update(logo_upload_id: used.public_id)
      expect(response).to be_v5_error(422, "upload_not_ready", param: "logo_upload_id")
    end
  end

  describe "transparency" do
    v5_role_matrix("organizations.enable_transparency", allowed: :manager) { |token, event| v5_request "organizations.enable_transparency", path_params: { id: event.public_id }, token: }
    v5_role_matrix("organizations.disable_transparency", allowed: :manager, public: true) { |token, event| v5_request "organizations.disable_transparency", path_params: { id: event.public_id }, token: }

    it_behaves_like "a v5 confirmed operation", "organizations.enable_transparency", state: -> { event.reload.is_public? } do
      let(:confirmed_user) { user }
      let(:confirmed_request) { { path_params: { id: event.public_id } } }
    end

    it "turns it on and off, once each" do
      request = ->(action) { v5_request("organizations.#{action}", path_params: { id: event.public_id }, token:) }
      expect { request.call(:enable_transparency) }.to emit_v5_event("organization.updated")
      expect { request.call(:enable_transparency) }.not_to emit_v5_event("organization.updated")
      event.reload.update!(is_indexable: true)
      request.call(:disable_transparency)
      expect(v5_body).to include(transparent: false, indexable: false)
    end

    it "can't be turned on with some plans" do
      event.plan.update!(type: "Event::Plan::SalaryAccount")
      v5_request("organizations.enable_transparency", path_params: { id: event.public_id }, token:)
      expect(response).to be_v5_error(422, "invalid_state")
    end
  end
end
