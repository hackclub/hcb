# frozen_string_literal: true

require "rails_helper"

RSpec.describe OrganizerPositionInvite::RequestsController, type: :controller do
  include SessionSupport

  describe "#create" do
    let_it_be(:event) { create(:event) }
    let_it_be(:visitor) { create(:user) }

    let(:link) { event.organizer_position_invite_links.create!(creator: create(:user)) }

    before { create_session(visitor, verified: true) }

    it "asks to join through a link's token" do
      post(:create, params: { link_id: link.public_token })

      expect(link.requests.sole.requester).to eq(visitor)
    end

    it "doesn't accept a new link's hashid" do
      expect { post(:create, params: { link_id: link.hashid }) }.to raise_error(ActiveRecord::RecordNotFound)
      expect(link.requests).to be_empty
    end

    it "accepts the hashid of a link made before tokens" do
      link.update_columns(public_token: nil, legacy_url: true)

      post(:create, params: { link_id: link.hashid })

      expect(link.requests.sole.requester).to eq(visitor)
    end
  end
end
