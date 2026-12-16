# frozen_string_literal: true

require "rails_helper"

RSpec.describe Api::V4::OrganizerPositionsController do
  describe "#removal_request" do
    let(:event) { create(:event) }
    let(:user) { create(:user) }
    let(:target_position) { create(:organizer_position, event:, role: :member) }

    def post_removal_request(organizer_position, viewer: user, scopes: nil)
      token = create(:api_token, user: viewer, scopes:)
      request.headers["Authorization"] = "Bearer #{token.token}"
      post(:removal_request, params: { id: organizer_position.public_id, reason: "Leaving" }, as: :json)
    end

    def file_request_for(organizer_position, **attributes)
      OrganizerPositionDeletionRequest.create!(organizer_position:, submitted_by: organizer_position.user, reason: "Leaving", **attributes)
    end

    context "as a member" do
      let!(:own_position) { create(:organizer_position, user:, event:, role: :member) }

      it "files a request for their own position" do
        post_removal_request(own_position)

        expect(response).to have_http_status(:created), response.body
        expect(own_position.organizer_position_deletion_requests.sole).to have_attributes(submitted_by: user, reason: "Leaving")
      end

      it "does not file a second request while the first is under review" do
        post_removal_request(own_position)
        post_removal_request(own_position)

        expect(response).to have_http_status(:forbidden)
        expect(own_position.organizer_position_deletion_requests.count).to eq(1)
      end

      it "does not file a second request while the first is open and assigned" do
        file_request_for(own_position, assignee: create(:user, :make_admin))

        post_removal_request(own_position)

        expect(response).to have_http_status(:forbidden)
        expect(own_position.organizer_position_deletion_requests.count).to eq(1)
      end

      it "files a new request once an earlier one has been closed" do
        file_request_for(own_position, closed_at: 1.day.ago)

        post_removal_request(own_position)

        expect(response).to have_http_status(:created), response.body
        expect(own_position.organizer_position_deletion_requests.count).to eq(2)
      end

      it "does not file a request for another user's position" do
        post_removal_request(target_position)

        expect(response).to have_http_status(:forbidden)
        expect(target_position.organizer_position_deletion_requests).to be_empty
      end
    end

    context "as a manager" do
      before { create(:organizer_position, user:, event:, role: :manager) }

      it "files a request for another user's position" do
        post_removal_request(target_position)

        expect(response).to have_http_status(:created), response.body
        expect(target_position.organizer_position_deletion_requests.sole.submitted_by).to eq(user)
      end

      it "does not file a second request while the first is under review" do
        post_removal_request(target_position)
        post_removal_request(target_position)

        expect(response).to have_http_status(:forbidden)
        expect(target_position.organizer_position_deletion_requests.count).to eq(1)
      end
    end

    context "as a user outside the organization" do
      it "does not file a request" do
        post_removal_request(target_position)

        expect(response).to have_http_status(:forbidden)
        expect(target_position.organizer_position_deletion_requests).to be_empty
      end
    end

    context "as an admin with the admin:write scope" do
      let(:user) { create(:user, :make_admin) }

      it "files a request while another is under review" do
        file_request_for(target_position)

        post_removal_request(target_position, scopes: "admin:write")

        expect(response).to have_http_status(:created), response.body
        expect(target_position.organizer_position_deletion_requests.count).to eq(2)
      end
    end
  end
end
