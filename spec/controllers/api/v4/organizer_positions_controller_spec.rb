# frozen_string_literal: true

require "rails_helper"

RSpec.describe Api::V4::OrganizerPositionsController do
  describe "#removal_request" do
    let(:position) { create(:organizer_position, role: :member) }

    def request_removal(as: position.user)
      token = create(:api_token, user: as)
      request.headers["Authorization"] = "Bearer #{token.plaintext_token}"
      post(:removal_request, params: { id: position.public_id, reason: "Leaving" }, as: :json)
    end

    it "files a request when nothing is open" do
      expect { request_removal }.to change(position.organizer_position_deletion_requests, :count).by(1)
      expect(response).to have_http_status(:created)
    end

    it "refuses a second request from the member or a manager while one is open, even if it's assigned" do
      manager = create(:organizer_position, event: position.event, role: :manager).user
      open_request = OrganizerPositionDeletionRequest.create!(organizer_position: position, submitted_by: position.user, reason: "Leaving")

      [nil, create(:user, :make_admin)].each do |assignee|
        open_request.update!(assignee:)

        [position.user, manager].each do |user|
          expect { request_removal(as: user) }.not_to change(OrganizerPositionDeletionRequest, :count)
          expect(response).to have_http_status(:bad_request)
          expect(response.parsed_body["error"]).to eq("invalid_operation")
        end
      end
    end
  end
end
