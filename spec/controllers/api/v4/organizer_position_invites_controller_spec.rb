# frozen_string_literal: true

require "rails_helper"

RSpec.describe Api::V4::OrganizerPositionInvitesController do
  render_views

  describe "#show with expand=organization,payments_enabled" do
    it "doesn't tell an invitee whether the organization uses Payments" do
      event = create(:event)
      Flipper.enable(:payments_contractors_refresh_2026_06_26, event)
      invite = create(:organizer_position_invite, event:)
      request.headers["Authorization"] = "Bearer #{create(:api_token, user: invite.user).plaintext_token}"

      get :show, params: { id: invite.public_id, expand: "organization,payments_enabled" }, as: :json

      expect(response).to have_http_status(:ok), response.body
      expect(response.parsed_body["organization"]).to include("id" => event.public_id, "payments_enabled" => false)
    end
  end
end
