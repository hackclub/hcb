# frozen_string_literal: true

require "rails_helper"

RSpec.describe OrganizerPositionInvite::LinksController, type: :controller do
  include SessionSupport

  render_views

  let_it_be(:event) { create(:event) }
  let_it_be(:manager) { create(:user) }
  let_it_be(:visitor) { create(:user) }

  before_all { create(:organizer_position, event:, user: manager, role: :manager) }

  let(:link) { event.organizer_position_invite_links.create!(creator: manager) }

  def make_old(link)
    link.update_columns(public_token: nil, legacy_url: true)
  end

  describe "#show" do
    before { create_session(visitor, verified: true) }

    it "opens a link by its token" do
      get(:show, params: { id: link.public_token })

      expect(response).to have_http_status(:ok)
      expect(response.body).to include(requests_path(link_id: link.public_token))
    end

    it "doesn't open a new link by its hashid" do
      expect { get(:show, params: { id: link.hashid }) }.to raise_error(ActiveRecord::RecordNotFound)
    end

    it "opens a link made before tokens by its old URL until it expires" do
      make_old(link)

      get(:show, params: { id: link.hashid })
      expect(response).to have_http_status(:ok)
      expect(response.body).to include(event.name)

      link.update_columns(created_at: 31.days.ago)
      get(:show, params: { id: link.hashid })
      expect(response).to redirect_to(root_path)
      expect(flash[:error]).to eq("This invite link has expired.")
    end
  end

  describe "#index" do
    before { create_session(manager, verified: true) }

    it "lists links by their token" do
      link

      get(:index, params: { event_id: event.slug })

      expect(response.body).to include(link_url(link.public_token), deactivate_link_path(link.public_token))
      expect(response.body).not_to include(link_path(link.hashid))
    end

    it "lists links that aren't backfilled yet by their old URL" do
      make_old(link)

      get(:index, params: { event_id: event.slug })

      expect(response.body).to include(link_url(link.hashid))
    end
  end

  describe "#deactivate" do
    before { create_session(manager, verified: true) }

    it "deactivates a link by its token" do
      post(:deactivate, params: { id: link.public_token }, format: :turbo_stream)

      expect(link.reload).to be_deactivated
    end
  end
end
