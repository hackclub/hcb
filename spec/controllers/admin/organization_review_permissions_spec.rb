# frozen_string_literal: true

require "rails_helper"

# Auditors can browse the redesigned organization screens, but only admins see
# the controls that approve, reject or create organizations.
RSpec.describe AdminController, type: :controller do
  include SessionSupport
  render_views

  let_it_be(:pending_event) { create(:event, aasm_state: :pending) }
  let_it_be(:approved_event) { create(:event, aasm_state: :approved) }

  before do
    Flipper.enable(Admin::SidebarLayout::FLAG, user)
    create_session(user, verified: true)
  end

  def action_buttons(event)
    page = Capybara.string(response.body)
    [event_toggle_approved_admin_path(event), event_reject_admin_path(event)].flat_map do |path|
      page.all("form[action='#{path}'] button").map(&:text)
    end
  end

  context "as an auditor" do
    let_it_be(:user) { create(:user, :make_auditor) }

    it "shows the review modal without approve or reject" do
      get :event_process, params: { id: pending_event.friendly_id }

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("waiting on your review")
      expect(action_buttons(pending_event)).to be_empty
    end

    it "shows an approved organization without mark-as-pending or reject" do
      get :event_process, params: { id: approved_event.friendly_id }

      expect(action_buttons(approved_event)).to be_empty
    end

    it "hides the new organization actions on the organizations table" do
      get :events

      expect(response.body).not_to include(%(href="#{event_new_admin_index_path}"))
      expect(response.body).not_to include(%(href="#{event_new_from_airtable_admin_index_path}"))
    end

    it "hides the create buttons on the creation forms" do
      get :event_new

      expect(Capybara.string(response.body)).to have_no_button("Create organization")

      get :event_new_from_airtable

      expect(Capybara.string(response.body)).to have_no_button("Create organization")
    end
  end

  context "as an admin" do
    let_it_be(:user) { create(:user, :make_admin) }

    it "shows approve and reject on a pending organization" do
      get :event_process, params: { id: pending_event.friendly_id }

      expect(action_buttons(pending_event)).to eq(["Approve", "Reject"])
    end

    it "shows mark-as-pending and reject on an approved organization" do
      get :event_process, params: { id: approved_event.friendly_id }

      expect(action_buttons(approved_event)).to eq(["Mark as pending", "Reject"])
    end

    it "shows the new organization actions on the organizations table" do
      get :events

      expect(response.body).to include(%(href="#{event_new_admin_index_path}"))
      expect(response.body).to include(%(href="#{event_new_from_airtable_admin_index_path}"))
    end

    it "shows the create buttons on the creation forms" do
      get :event_new

      expect(Capybara.string(response.body)).to have_button("Create organization")

      get :event_new_from_airtable

      expect(Capybara.string(response.body)).to have_button("Create organization")
    end
  end
end
