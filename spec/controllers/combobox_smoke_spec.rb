# frozen_string_literal: true

require "rails_helper"

# `combobox_tag` is rendered on ~25 pages. These guard the helper's contract
# with its call sites: that each page still renders a wired-up combobox.
RSpec.describe "combobox rendering" do
  include SessionSupport

  # Freeing the derived id for the visible input is what lets `form.label` point
  # at something focusable, which the gem's random ids never did. It only holds
  # while the label targets the attribute the picker submits (`event_id`, not
  # `event`) and no `id:` override displaces the derived id — both of which have
  # silently regressed before.
  shared_examples "a labelled picker" do
    it "labels the picker with a `for` that resolves to it" do
      doc = Nokogiri::HTML(response.body)
      combobox = doc.at_css("input[role=combobox]")

      expect(combobox).to be_present
      expect(doc.at_css("label[for='#{combobox['id']}']")).to be_present
    end
  end

  describe AdminController, type: :controller do
    render_views

    it "renders every admin page that uses combobox_tag" do
      admin = create(:user, :make_admin)
      create(:event, name: "Hack Club HQ")
      create_session(admin, verified: true)

      %i[
        ach checks donations invoices users disbursements recurring_donations
        sponsors bank_fees wires reimbursements account_numbers google_workspaces
        paypal_transfers wise_transfers ledger pending_ledger
        stripe_card_personalization_designs event_new
      ].each do |action|
        get action

        expect(response).to have_http_status(:ok), "#{action} returned #{response.status}"
        expect(response.body).to include('data-controller="combobox"'), "#{action} rendered no combobox"
      end
    end

    # The bulk-map control at the bottom of the ledger shares a field name with
    # the filter form at the top, so it has to override the derived DOM id.
    it "does not emit a duplicate DOM id on the ledger's two event fields" do
      admin = create(:user, :make_admin)
      create_session(admin, verified: true)

      get :ledger

      doc = Nokogiri::HTML(response.body)
      combobox_ids = doc.css("input[role=combobox]").map { |el| el["id"] }
      all_ids = doc.css("[id]").map { |el| el["id"] }.tally

      expect(combobox_ids).to include("event_id", "bulk_map_event_id")
      expect(combobox_ids.map { |id| all_ids[id] }).to all(eq(1))
    end

    # `combobox_tag` renders the preselected label and badge itself, while the
    # dropdown rows come from the search endpoint. If the two disagree, the field
    # silently changes the moment the user re-picks the value it already had.
    describe "preselected label agreement" do
      [true, false].each do |as_admin|
        context "as #{as_admin ? 'an admin' : 'a non-admin auditor'}" do
          it "renders an event with the label event_search returns for it" do
            viewer = create(:user, as_admin ? :make_admin : :make_auditor)
            event = create(:event, name: "Hack Club HQ")
            create_session(viewer, verified: true)

            get :ledger, params: { event_id: event.id }
            rendered = Nokogiri::HTML(response.body)
                               .css("[data-combobox-url-value*='event_search']").first

            get(:event_search, params: { q: "Hack Club HQ" }, format: :json)
            from_endpoint = JSON.parse(response.body).find { |o| o["value"] == event.id.to_s }

            expect(rendered["data-combobox-label-value"]).to eq(from_endpoint["label"])
            expect(rendered["data-combobox-badge-value"]).to eq(from_endpoint["badge"])
          end

          it "renders a user with the label user_search returns for them" do
            viewer = create(:user, as_admin ? :make_admin : :make_auditor)
            user = create(:user, full_name: "Jane Doe")
            create_session(viewer, verified: true)

            get :ledger, params: { user_id: user.id }
            rendered = Nokogiri::HTML(response.body)
                               .css("[data-combobox-url-value*='user_search']").first

            get(:user_search, params: { q: "Jane Doe" }, format: :json)
            from_endpoint = JSON.parse(response.body).find { |o| o["value"] == user.id.to_s }

            expect(rendered["data-combobox-label-value"]).to eq(from_endpoint["label"])
            expect(rendered["data-combobox-badge-value"]).to eq(from_endpoint["badge"])
          end
        end
      end
    end
  end

  describe EventsController, type: :controller do
    render_views

    it "renders the parent organization picker in event settings" do
      admin = create(:user, :make_admin)
      event = create(:event)
      # Unrelated to the combobox, and would otherwise reach out to Airtable.
      allow_any_instance_of(Event).to receive(:airtable_record).and_return(nil)
      Flipper.enable(:parent_event_assignment_2025_09_18)
      create_session(admin, verified: true)

      get :edit, params: { id: event.slug, tab: "admin" }

      expect(response).to have_http_status(:ok)
      expect(response.body).to include('data-controller="combobox"')
    end

    # These used to list every admin's email in a <select>.
    it "renders the point-of-contact picker on the current point of contact in event settings" do
      admin = create(:user, :make_admin, full_name: "Orpheus Dino")
      event = create(:event, point_of_contact: admin)
      allow_any_instance_of(Event).to receive(:airtable_record).and_return(nil)
      create_session(admin, verified: true)

      get :edit, params: { id: event.slug, tab: "admin" }

      doc = Nokogiri::HTML(response.body)
      picker = doc.at_css(".combobox:has(#event_point_of_contact_id)")
      expect(picker["data-combobox-url-value"]).to include("admins=true")
      expect(picker["data-combobox-label-value"]).to eq("Orpheus Dino")
      expect(doc.at_css("label[for='event_point_of_contact_id']")).to be_present
    end

    it "starts the activation flow's point-of-contact picker on the admin activating" do
      admin = create(:user, :make_admin, full_name: "Orpheus Dino")
      event = create(:event, demo_mode: true)
      create_session(admin, verified: true)

      get :activation_flow, params: { event_id: event.slug }

      picker = Nokogiri::HTML(response.body).at_css(".combobox:has(#event_point_of_contact_id)")
      expect(picker["data-combobox-selected-value"]).to eq(admin.id.to_s)
    end
  end

  describe DisbursementsController, type: :controller do
    render_views

    it "renders the transfer form with two comboboxes wired for swapping" do
      admin = create(:user, :make_admin)
      event = create(:event, :with_positive_balance)
      create_session(admin, verified: true)

      get :new, params: { event_id: event.slug }

      expect(response).to have_http_status(:ok)
      expect(response.body.scan('data-swap-organizations-target="combobox"').size).to eq(2)
    end
  end

  describe SponsorsController, type: :controller do
    render_views

    # An auditor who is also a member of the org is the case that reaches this
    # form with the picker rendered.
    before do
      auditor = create(:user, :make_auditor)
      # Unrelated to the combobox; creating a sponsor otherwise calls Stripe.
      allow_any_instance_of(Sponsor).to receive(:create_stripe_customer)
      sponsor = create(:sponsor)
      create(:organizer_position, user: auditor, event: sponsor.event)
      create_session(auditor, verified: true)

      get :edit, params: { id: sponsor.id }
    end

    it_behaves_like "a labelled picker"

    # The picker and the fallback hidden field both submit `sponsor[event_id]`,
    # so the fallback must not render alongside it — the later field wins in
    # param parsing and would silently discard the picked org.
    it "renders the picker without a competing hidden field" do
      expect(response).to have_http_status(:ok)

      doc = Nokogiri::HTML(response.body)
      fields = doc.css("[name='sponsor[event_id]']")
      expect(fields.size).to eq(1)
      expect(fields.first["type"]).to eq("hidden")
      expect(fields.first["id"]).to be_nil

      all_ids = doc.css("[id]").map { |el| el["id"] }.tally
      combobox_ids = doc.css("input[role=combobox]").map { |el| el["id"] }
      expect(combobox_ids.map { |id| all_ids[id] }).to all(eq(1))
    end
  end

  describe EmburseTransactionsController, type: :controller do
    render_views

    before do
      admin = create(:user, :make_admin)
      create_session(admin, verified: true)

      get :edit, params: { id: create(:emburse_transaction).id }
    end

    it_behaves_like "a labelled picker"
  end

  describe TransactionsController, type: :controller do
    render_views

    # The picker sits inside an `admin_tool` block while `edit?` requires org
    # membership, so rendering it takes an admin who is also a member.
    before do
      admin = create(:user, :make_admin)
      event = create(:event)
      create(:organizer_position, user: admin, event:)
      # The view branches on `name`, which the legacy factory leaves nil.
      transaction = create(:transaction, name: "PURCHASE", fee_relationship: create(:fee_relationship, event:))
      create_session(admin, verified: true)

      get :edit, params: { id: transaction.id }
    end

    it_behaves_like "a labelled picker"
  end
end
