# frozen_string_literal: true

require "rails_helper"

# Auditors get read-only access to the admin area, so they must not be able to
# approve, reject or create organizations.
RSpec.describe "Admin organization decisions", type: :request do
  let(:admin) { create(:user, :make_admin) }
  let(:auditor) { create(:user, :make_auditor) }

  def sign_in_with(user)
    session = create(:user_session, user:, verified: true, expiration_at: 1.hour.from_now)
    allow_any_instance_of(SessionsHelper)
      .to receive(:find_current_session)
      .and_return(session)
  end

  # These actions look the organization up with Event.find, so the specs pass
  # its numeric id rather than the slug the path helper would generate.
  describe "PUT /admin/:id/event_toggle_approved" do
    let(:event) { create(:event, aasm_state: :pending) }

    it "refuses an auditor and leaves the organization pending" do
      sign_in_with(auditor)

      put event_toggle_approved_admin_path(event.id)

      expect(response).to redirect_to(events_admin_index_path)
      expect(flash[:error]).to eq("Only admins can approve, reject or create organizations.")
      expect(event.reload).to be_pending
    end

    it "lets an admin approve the organization" do
      sign_in_with(admin)

      put event_toggle_approved_admin_path(event.id)

      expect(response).to redirect_to(event_process_admin_path(event))
      expect(event.reload).to be_approved
    end
  end

  describe "PUT /admin/:id/event_reject" do
    let(:event) { create(:event, aasm_state: :pending) }

    it "refuses an auditor and leaves the organization pending" do
      sign_in_with(auditor)

      put event_reject_admin_path(event.id)

      expect(response).to redirect_to(events_admin_index_path)
      expect(event.reload).to be_pending
    end

    it "lets an admin reject the organization" do
      sign_in_with(admin)

      put event_reject_admin_path(event.id)

      expect(response).to redirect_to(event_process_admin_path(event))
      expect(event.reload).to be_rejected
    end
  end

  describe "POST /admin/event_create" do
    def create_organization
      post event_create_admin_index_path, params: {
        name: "Auditor test organization",
        organizer_email: "",
        point_of_contact_id: admin.id,
        country: "US",
        plan: Event::Plan::Standard.name,
        tags: [""]
      }
    end

    it "refuses an auditor and creates nothing" do
      sign_in_with(auditor)

      expect { create_organization }.not_to change(Event, :count)
      expect(response).to redirect_to(events_admin_index_path)
    end

    it "lets an admin create the organization" do
      sign_in_with(admin)

      expect { create_organization }.to change(Event, :count).by(1)
      expect(response).to redirect_to(events_admin_index_path)
      expect(Event.find_by(name: "Auditor test organization")).to be_present
    end
  end

  describe "POST /admin/event_create_from_airtable" do
    let(:record) do
      instance_double(Airrecord::Table, fields: { "Event Name" => "Airtable test organization", "Event Location" => "United States" })
    end

    before do
      allow(ApplicationsTable).to receive(:find).with("rec123").and_return(record)
      allow(record).to receive(:[]=)
      allow(record).to receive(:save)
    end

    it "refuses an auditor, creates nothing and never touches Airtable" do
      sign_in_with(auditor)

      expect { post event_create_from_airtable_admin_index_path, params: { airtable_record_id: "rec123" } }
        .not_to change(Event, :count)
      expect(response).to redirect_to(events_admin_index_path)
      expect(ApplicationsTable).not_to have_received(:find)
    end

    it "lets an admin create the organization" do
      sign_in_with(admin)

      expect { post event_create_from_airtable_admin_index_path, params: { airtable_record_id: "rec123" } }
        .to change(Event, :count).by(1)
      event = Event.find_by!(name: "Airtable test organization")
      expect(response).to redirect_to(event_path(event))
      expect(record).to have_received(:save)
    end
  end

  describe "the review and organizations pages" do
    let(:event) { create(:event, aasm_state: :pending) }

    it "hides the approve and reject buttons from an auditor" do
      sign_in_with(auditor)

      get event_process_admin_path(event)

      expect(response).to have_http_status(:ok)
      expect(response.body).not_to include("Approve event")
      expect(response.body).not_to include("Reject event")
    end

    it "shows the approve and reject buttons to an admin" do
      sign_in_with(admin)

      get event_process_admin_path(event)

      expect(response.body).to include("Approve event")
      expect(response.body).to include("Reject event")
    end

    it "hides the create organization links from an auditor" do
      sign_in_with(auditor)

      get events_admin_index_path

      expect(response).to have_http_status(:ok)
      expect(response.body).not_to include("Create a new organization")
    end

    it "shows the create organization links to an admin" do
      sign_in_with(admin)

      get events_admin_index_path

      expect(response.body).to include("Create a new organization")
    end
  end
end
