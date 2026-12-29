# frozen_string_literal: true

require "rails_helper"

RSpec.describe Api::V4::OrganizerPositionInvitesController do
  render_views

  around do |example|
    PublicActivity.with_tracking { example.run }
  end

  let(:manager) { create(:user) }
  let(:event) { create(:event, organizers: [manager]) }
  let(:invite) { create(:organizer_position_invite, event:, sender: manager) }

  before do
    manager.organizer_positions.find_by!(event:).update!(role: :manager)
  end

  def sign_in(user)
    token = create(:api_token, user:)
    request.headers["Authorization"] = "Bearer #{token.plaintext_token}"
  end

  def activity_for(key)
    PublicActivity::Activity.where(trackable: invite, key: "organizer_position_invite.#{key}").sole
  end

  it "logs accepting, owned by the invitee" do
    sign_in(invite.user)

    post(:accept, params: { id: invite.public_id }, as: :json)

    expect(response).to have_http_status(:ok)
    expect(activity_for(:accepted)).to have_attributes(owner: invite.user, recipient: invite.user, event_id: event.id)
  end

  it "logs declining, owned by the invitee" do
    sign_in(invite.user)

    post(:reject, params: { id: invite.public_id }, as: :json)

    expect(response).to have_http_status(:ok)
    expect(activity_for(:rejected)).to have_attributes(owner: invite.user, recipient: invite.user, event_id: event.id)
  end

  it "logs cancelling, owned by the manager" do
    sign_in(manager)

    delete(:destroy, params: { event_id: event.public_id, id: invite.public_id }, as: :json)

    expect(response).to have_http_status(:ok)
    expect(activity_for(:cancelled)).to have_attributes(owner: manager, recipient: invite.user, event_id: event.id)
  end
end
