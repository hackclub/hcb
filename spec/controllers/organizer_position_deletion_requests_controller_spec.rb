# frozen_string_literal: true

require "rails_helper"

RSpec.describe OrganizerPositionDeletionRequestsController, type: :controller do
  include SessionSupport
  render_views

  let_it_be(:admin) { create(:user, :make_admin) }
  let(:page) { Nokogiri::HTML(response.body) }
  let_it_be(:opdr) do
    OrganizerPositionDeletionRequest.create!(
      organizer_position: create(:organizer_position),
      submitted_by: admin,
      reason: "Left the team"
    )
  end

  before { create_session(admin, verified: true) }

  it "keeps the list and a request in the app layout without the admin redesign" do
    get :index
    expect(page.at_css("main.admin-app")).to be_nil

    get :show, params: { id: opdr.id }
    expect(page.at_css("main.admin-app")).to be_nil
    expect(page.at_css("turbo-frame#organizer_position_deletion_request_#{opdr.id}")).to be_nil
  end

  context "with the admin redesign" do
    before { Flipper.enable(Admin::SidebarLayout::FLAG, admin) }

    it "opens requests from the list in a popover" do
      get :index

      expect(page.at_css("main.admin-app")).to be_present
      expect(page.at_css("a[data-popover-frame-id='organizer_position_deletion_request_#{opdr.id}']")).to be_present
    end

    it "renders a request in the admin shell" do
      get :show, params: { id: opdr.id }

      expect(page.at_css("main.admin-app")).to be_present
      expect(page.at_css("turbo-frame#organizer_position_deletion_request_#{opdr.id}")).to be_present
    end

    it "renders only the frame for the popover" do
      request.headers["Turbo-Frame"] = "organizer_position_deletion_request_#{opdr.id}"

      get :show, params: { id: opdr.id }

      expect(page.at_css("main.admin-app")).to be_nil
      expect(page.at_css("turbo-frame#organizer_position_deletion_request_#{opdr.id}")).to be_present
    end
  end

  describe "requesting a removal" do
    let(:position) { create(:organizer_position, role: :reader) }
    let(:event) { position.event }

    def request_removal
      post :create, params: { organizer_position_deletion_request: { organizer_position_id: position.id, reason: "Leaving" } }
    end

    def file_request(**attributes)
      OrganizerPositionDeletionRequest.create!(organizer_position: position, submitted_by: position.user, reason: "Leaving", **attributes)
    end

    context "for yourself" do
      before { create_session(position.user, verified: true) }

      it "works when nothing is open" do
        file_request(assignee: admin, closed_at: Time.current)

        get :new, params: { event_id: event.slug, organizer_position_id: position.user.slug }
        expect(response).to have_http_status(:ok)

        expect { request_removal }.to change(position.organizer_position_deletion_requests, :count).by(1)
        expect(flash[:success]).to be_present
      end

      it "says there's already an open request, unassigned or assigned" do
        open_request = file_request

        [nil, admin].each do |assignee|
          open_request.update!(assignee:)

          get :new, params: { event_id: event.slug, organizer_position_id: position.user.slug }
          expect(response).to redirect_to(event_team_path(event))
          expect(flash[:info]).to include("already an open removal request")

          expect { request_removal }.not_to change(OrganizerPositionDeletionRequest, :count)
          expect(response).to redirect_to(event_team_path(event))
        end
      end
    end

    it "doesn't tell someone who can't request the removal about an open one" do
      file_request
      create_session(create(:organizer_position, event:, role: :member).user, verified: true)

      request_removal

      expect(flash[:info]).to be_nil
      expect(flash[:error]).to eq("You are not authorized to perform this action.")
    end

    it "doesn't let an admin file another request while one is open" do
      file_request

      expect { request_removal }.not_to change(OrganizerPositionDeletionRequest, :count)
      expect(response).to redirect_to(event_team_path(event))
      expect(flash[:info]).to include("already an open removal request")
    end
  end
end
