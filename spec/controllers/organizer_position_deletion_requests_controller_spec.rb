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
end
