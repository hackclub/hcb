# frozen_string_literal: true

require "rails_helper"

RSpec.describe "v5 tags", type: :request do
  let_it_be(:event) { create(:event, :with_positive_balance) }
  let_it_be(:user) { create(:user) }
  let_it_be(:tag) { create(:tag, event:, label: "Travel", color: "blue") }
  before_all { create(:organizer_position, user:, event:, role: :member) }

  let(:token) { v5_token(user, scopes: "tags:write") }
  let(:body) { { organization_id: event.public_id, label: "Venue", color: "green", emoji: "🏟️" } }

  describe "tags.list" do
    v5_role_matrix("tags.list", allowed: :reader) { |token, event| v5_request "tags.list", query: { organization_id: event.public_id }, token: }
    v5_role_matrix("tags.list", allowed: :reader, public: true) { |token, event| v5_request "tags.list", query: { organization_id: event.public_id }, token: }

    it_behaves_like "a v5 list", "tags.list" do
      let(:list_token) { token }
      let(:list_query) { { organization_id: event.public_id } }
      def create_list_item(_index) = create(:tag, event:)
    end

    it "only returns what the caller is a member of without organization_id, even if more is public" do
      create(:tag, event: create(:event, is_public: true))
      v5_request "tags.list", token: token

      expect(v5_ids).to eq([tag.public_id])
    end

    it "searches labels" do
      create(:tag, event:, label: "100%")
      v5_request("tags.list", query: { search: "TRAV" }, token:)
      expect(v5_ids).to eq([tag.public_id])
      v5_request("tags.list", query: { search: "%" }, token:)
      expect(v5_body[:data].pluck(:label)).to eq(["100%"])
    end

    it "needs an organization without a token" do
      v5_request "tags.list"
      expect(response).to be_v5_error(400, "invalid_request", param: "organization_id")
    end

    it "only covers the organizations of a limited token" do
      other = create(:event)
      create(:organizer_position, user:, event: other)
      theirs = create(:tag, event: other)

      v5_request "tags.list", token: v5_token(user, scopes: "tags:read", organizations: [other])
      expect(v5_ids).to eq([theirs.public_id])
    end
  end

  describe "tags.retrieve" do
    v5_role_matrix("tags.retrieve", allowed: :reader) { |token, event| v5_request "tags.retrieve", path_params: { id: create(:tag, event:).public_id }, token: }
    v5_role_matrix("tags.retrieve", allowed: :reader, public: true) { |token, event| v5_request "tags.retrieve", path_params: { id: create(:tag, event:).public_id }, token: }

    it "says what the caller can do with it" do
      v5_request("tags.retrieve", path_params: { id: tag.public_id }, token:)
      expect(v5_body).to include(label: "Travel", organization_id: event.public_id, position: nil, permissions: { update: true, delete: true })

      v5_request "tags.retrieve", path_params: { id: tag.public_id }, token: v5_token(user, scopes: "tags:read")
      expect(v5_body[:permissions]).to eq(update: false, delete: false)
    end
  end

  describe "tags.create" do
    v5_role_matrix("tags.create", allowed: :member) { |token, event| v5_request "tags.create", body: { organization_id: event.public_id, label: "New", color: "red", emoji: "🚆" }, token: }

    it_behaves_like "a v5 idempotent create", "tags.create", count: -> { Tag.count } do
      let(:create_token) { token }
      let(:create_body) { body }
      let(:other_body) { body.merge(label: "Other") }
    end

    it "creates a tag" do
      expect { v5_request "tags.create", body:, token: }.to emit_v5_event("tag.created")
      expect(response).to have_http_status(:created)
      expect(response.headers["Location"]).to end_with("/api/v5/tags/#{v5_body[:id]}")
    end

    it "refuses a label the organization has, and more than one emoji" do
      v5_request("tags.create", body: body.merge(label: "travel"), token:)
      expect(response).to be_v5_error(422, "validation_failed", param: "label")

      v5_request("tags.create", body: body.merge(emoji: "🚆🚆"), token:)
      expect(response).to be_v5_error(422, "validation_failed", param: "emoji")
    end

    it "refuses an organization in demo mode" do
      event.update!(demo_mode: true)
      v5_request("tags.create", body:, token:)
      expect(response).to be_v5_error(422, "organization_frozen")
    end
  end

  describe "tags.update" do
    v5_role_matrix("tags.update", allowed: :member) { |token, event| v5_request "tags.update", path_params: { id: create(:tag, event:).public_id }, body: { label: "Renamed" }, token: }
    v5_role_matrix("tags.update", allowed: :member, public: true) { |token, event| v5_request "tags.update", path_params: { id: create(:tag, event:).public_id }, body: { label: "Renamed" }, token: }

    def update(**body) = v5_request("tags.update", path_params: { id: tag.public_id }, body:, token:)

    it "moves the tag and numbers the others around it" do
      others = create_list(:tag, 2, event:)
      expect { update(position: 2) }.to emit_v5_event("tag.updated").for(others.first)

      expect(v5_body[:position]).to eq(2)
      expect(event.tags.reload.map { |tag| [tag, tag.sort_index] }).to eq([[others[0], 0], [others[1], 1], [tag, 2]])
    end

    it "changes nothing when the position is past the end" do
      update(label: "New", position: 1)

      expect(response).to be_v5_error(422, "validation_failed", param: "position")
      expect(tag.reload.label).to eq("Travel")
    end

    it "writes no event for no change, and refuses null" do
      expect { update(label: "Travel") }.not_to emit_v5_event("tag.updated")
      update(label: nil)
      expect(response).to be_v5_error(400, "invalid_request", param: "label")
    end
  end

  describe "tags.delete" do
    v5_role_matrix("tags.delete", allowed: :member) { |token, event| v5_request "tags.delete", path_params: { id: create(:tag, event:).public_id }, token: }

    it "deletes the tag" do
      expect { v5_request "tags.delete", path_params: { id: tag.public_id }, token: }.to emit_v5_event("tag.deleted").for(tag)
      expect(v5_body).to eq(id: tag.public_id, object: "tag", deleted: true)

      v5_request("tags.delete", path_params: { id: tag.public_id }, token:)
      expect(response).to be_v5_error(404, "not_found")
    end
  end
end
