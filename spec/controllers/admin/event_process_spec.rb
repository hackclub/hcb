# frozen_string_literal: true

require "rails_helper"

# The organizations table opens #event_process in a modal (a lazy turbo frame).
# Approving or rejecting goes back to the referring page (Admin::ReviewRedirect),
# so the admin lands on the same page of results.
RSpec.describe AdminController, type: :controller do
  include SessionSupport
  render_views

  before do
    admin = create(:user, :make_admin)
    Flipper.enable(Admin::SidebarLayout::FLAG, admin)
    create_session(admin, verified: true)
  end

  describe "#event_process" do
    let_it_be(:event) { create(:event, aasm_state: :approved) }

    it "renders inside the modal's frame without the admin layout" do
      frame_id = ActionView::RecordIdentifier.dom_id(event, :event_process_frame)
      request.headers["Turbo-Frame"] = frame_id
      get :event_process, params: { id: event.friendly_id }

      expect(response).to have_http_status(:ok)
      expect(response.body).to include(%(id="#{frame_id}"))
      # The layout's sidebar must not be re-rendered inside the modal.
      expect(response.body).not_to include("HCB Admin")
    end

    it "keeps the full admin layout for a frame request without the sidebar flag" do
      Flipper.disable(Admin::SidebarLayout::FLAG)
      request.headers["Turbo-Frame"] = ActionView::RecordIdentifier.dom_id(event, :event_process_frame)
      get :event_process, params: { id: event.friendly_id }

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("HCB Admin")
    end

    it "renders standalone with the layout, without the modal's close button" do
      get :event_process, params: { id: event.friendly_id }

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("HCB Admin")
      expect(response.body).not_to include(ActionView::RecordIdentifier.dom_id(event, :event_process_title))
    end

  end

  describe "#event_toggle_approved" do
    let_it_be(:event) { create(:event, aasm_state: :pending) }

    it "returns to the organizations table when it was reviewed from there" do
      request.env["HTTP_REFERER"] = "http://test.host/admin/events?page=3"

      put :event_toggle_approved, params: { id: event.id }

      expect(response).to redirect_to("/admin/events?page=3")
      expect(flash[:success]).to be_present
      expect(event.reload).to be_approved
    end

    it "falls back to the standalone page without a referrer" do
      put :event_toggle_approved, params: { id: event.id }

      expect(response).to redirect_to(event_process_admin_path(event))
    end

    it "goes to the standalone page without the sidebar flag, as before" do
      Flipper.disable(Admin::SidebarLayout::FLAG)
      request.env["HTTP_REFERER"] = "http://test.host/admin/events?page=3"

      put :event_toggle_approved, params: { id: event.id }

      expect(response).to redirect_to(event_process_admin_path(event))
    end

    it "refuses to bounce off-host" do
      request.env["HTTP_REFERER"] = "https://evil.example.com/admin/events"

      put :event_toggle_approved, params: { id: event.id }

      expect(response).to redirect_to(event_process_admin_path(event))
    end

    it "finds the organization by its slug" do
      put :event_toggle_approved, params: { id: event.friendly_id }

      expect(response).to redirect_to(event_process_admin_path(event))
      expect(event.reload).to be_approved
    end
  end

  describe "#event_reject" do
    let_it_be(:event) { create(:event, aasm_state: :pending) }

    it "returns to the organizations table when it was reviewed from there" do
      request.env["HTTP_REFERER"] = "http://test.host/admin/events?q=hack"

      put :event_reject, params: { id: event.id }

      expect(response).to redirect_to("/admin/events?q=hack")
      expect(event.reload).to be_rejected
    end

    it "finds the organization by its slug" do
      put :event_reject, params: { id: event.friendly_id }

      expect(response).to redirect_to(event_process_admin_path(event))
      expect(event.reload).to be_rejected
    end
  end

  describe "the organizations table" do
    it "opens the review modal instead of navigating away" do
      event = create(:event, aasm_state: :approved)

      get :events

      modal_id = ActionView::RecordIdentifier.dom_id(event, :event_process_modal)

      # The trigger opens the modal. Its href is the standalone page, so a
      # modifier click still opens the review in a new tab.
      expect(response.body).to include(%(<a data-modal="#{modal_id}" href="#{event_process_admin_path(event)}">Review</a>))
      expect(response.body).to include(%(<dialog id="#{modal_id}"))
      # Lazy, so a page of organizations doesn't fire a request per row.
      expect(response.body).to include(%(loading="lazy"))
      expect(response.body).to include(%(src="#{event_process_admin_path(event)}"))
    end
  end
end
