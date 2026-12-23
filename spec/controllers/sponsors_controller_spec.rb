# frozen_string_literal: true

require "rails_helper"

describe SponsorsController do
  include SessionSupport

  render_views

  before do
    allow_any_instance_of(Sponsor).to receive(:create_stripe_customer).and_return(true)
    allow_any_instance_of(Sponsor).to receive(:update_stripe_customer).and_return(true)
    create_session(user, verified: true)
  end

  let_it_be(:user) { create(:user) }
  let_it_be(:event) { create(:event, organizers: [user]) }
  # Per example: creating a sponsor calls Stripe, which the rspec-mocks stub
  # above stands in for, and those can't run in before_all.
  let!(:sponsor) { create(:sponsor, event:, name: "Raviga Capital", address_country: "US") }

  describe "event_index" do
    it "lists the event's sponsors" do
      other_sponsor = create(:sponsor, name: "Hooli")

      get :event_index, params: { event_id: event.friendly_id }

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("Raviga Capital")
      expect(response.body).not_to include(other_sponsor.name)
    end

    it "totals invoices the way the invoices page does" do
      create(:invoice, sponsor:, event:, item_amount: 500_00, due_date: 30.days.from_now).update_columns(aasm_state: "paid_v2", archived_at: Time.current)
      create(:invoice, sponsor:, event:, item_amount: 200_00, due_date: 30.days.from_now)
      create(:invoice, sponsor:, event:, item_amount: 70_00, due_date: 30.days.from_now).update_columns(archived_at: Time.current)
      create(:invoice, sponsor:, event:, item_amount: 30_00, due_date: 30.days.from_now).update_columns(aasm_state: "void_v2")

      get :event_index, params: { event_id: event.friendly_id }

      expect(response.body).to include("$700.00")
    end

    it "filters sponsors by search query" do
      create(:sponsor, event:, name: "Pied Piper")

      get :event_index, params: { event_id: event.friendly_id, q: "Pied" }

      expect(response.body).to include("Pied Piper")
      expect(response.body).not_to include("Raviga Capital")
    end

    it "doesn't claim there are no contacts on an out-of-range page" do
      get :event_index, params: { event_id: event.friendly_id, page: 99 }

      expect(response).to have_http_status(:ok)
      expect(response.body).not_to include("No contacts yet")
    end

    it "is not available to users outside the event" do
      create_session(create(:user), verified: true)

      get :event_index, params: { event_id: event.friendly_id }

      expect(response).not_to have_http_status(:ok)
    end
  end

  describe "index" do
    it "turns away organizers" do
      get :index

      expect(response).to redirect_to(root_path)
    end

    it "renders for auditors" do
      create_session(create(:user, access_level: :auditor), verified: true)

      get :index

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("Raviga Capital")
    end
  end

  describe "new" do
    it "renders for the event's organizers" do
      get :new, params: { event_id: event.id }

      expect(response).to have_http_status(:ok)
      # HTML-escaped on the page, and the event factory's Faker name can carry an apostrophe ("O'Kon")
      expect(response.body).to include(ERB::Util.html_escape(event.name))
    end

    it "renders for admins without an event" do
      create_session(create(:user, access_level: :admin), verified: true)

      get :new

      expect(response).to have_http_status(:ok)
    end
  end

  describe "show" do
    it "renders with the sponsor's invoices" do
      create(:invoice, sponsor:, event:, item_description: "Silver Sponsorship", due_date: 30.days.from_now)

      get :show, params: { id: sponsor.friendly_id }

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("United States")
      expect(response.body).to include("Silver Sponsorship")
    end

    it "renders just the popover's frame, with the contact's totals" do
      create(:invoice, sponsor:, event:, item_amount: 200_00, item_description: "Silver Sponsorship", due_date: 30.days.from_now)
      request.headers["Turbo-Frame"] = "sponsor_#{sponsor.id}"

      get :show, params: { id: sponsor.friendly_id, frame: true }

      expect(response).to have_http_status(:ok)
      expect(response.body).to include(%(<turbo-frame id="sponsor_#{sponsor.id}"))
      expect(response.body).to include("200.00")
      expect(response.body).to include("Silver Sponsorship")
    end
  end

  describe "edit" do
    it "renders" do
      get :edit, params: { id: sponsor.friendly_id }

      expect(response).to have_http_status(:ok)
    end

    it "renders the form in the popover's frame" do
      request.headers["Turbo-Frame"] = "sponsor_#{sponsor.id}"

      get :edit, params: { id: sponsor.friendly_id, frame: true }

      expect(response.body).to include(%(<turbo-frame id="sponsor_#{sponsor.id}"))
      expect(response.body).to include(%(data-turbo-frame="sponsor_#{sponsor.id}"))
    end
  end

  describe "update" do
    it "updates the sponsor's country" do
      patch :update, params: { id: sponsor.friendly_id, sponsor: { address_country: "CA" } }

      expect(response).to redirect_to(sponsor_path(sponsor))
      expect(sponsor.reload.address_country).to eq("CA")
    end

    context "from the popover" do
      before { request.headers["Turbo-Frame"] = "sponsor_#{sponsor.id}" }

      it "renders the contact's details, refreshing its row behind the popover" do
        patch :update, params: { id: sponsor.friendly_id, frame: true, sponsor: { name: "Hooli" } }

        expect(response).to have_http_status(:ok)
        expect(response.body).to include(%(target="row_sponsor_#{sponsor.id}"))
        expect(response.body).to include("Contact updated.")
        expect(sponsor.reload.name).to eq("Hooli")
      end

      it "re-renders the form when the contact is invalid" do
        patch :update, params: { id: sponsor.friendly_id, frame: true, sponsor: { name: "" } }

        expect(response).to have_http_status(:unprocessable_content)
        expect(response.body).to include(%(data-turbo-frame="sponsor_#{sponsor.id}"))
        expect(response.body).to include("Name can&#39;t be blank")
      end
    end
  end

  describe "destroy" do
    before { allow_any_instance_of(Sponsor).to receive(:destroy_stripe_customer).and_return(true) }

    it "doesn't let a member delete a sponsor or void its open invoices" do
      member = create(:user)
      create(:organizer_position, event:, user: member, role: :member)
      invoice = create(:invoice, sponsor:, event:, due_date: 30.days.from_now)
      create_session(member, verified: true)
      expect_any_instance_of(Invoice).not_to receive(:close_stripe_invoice)

      delete :destroy, params: { id: sponsor.friendly_id }

      expect(response).to redirect_to(root_path)
      expect(Sponsor.exists?(sponsor.id)).to be(true)
      expect(Invoice.exists?(invoice.id)).to be(true)
    end

    it "lets a manager delete a sponsor" do
      manager = create(:user)
      create(:organizer_position, event:, user: manager, role: :manager)
      create_session(manager, verified: true)

      delete :destroy, params: { id: sponsor.friendly_id }

      expect(response).to redirect_to(sponsors_path)
      expect(Sponsor.exists?(sponsor.id)).to be(false)
    end
  end
end
