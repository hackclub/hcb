# frozen_string_literal: true

require "rails_helper"

RSpec.describe PayeesController do
  include SessionSupport

  describe "POST #create" do
    let(:user) { create(:user) }
    let(:event) { create(:event, organizers: [user]) }

    before do
      Flipper.enable(:payments_contractors_refresh_2026_06_26, event)
      create_session(user, verified: true)
    end

    context "on the manual path" do
      before do
        Flipper.enable(:manual_payees_2026_08_05, event)
      end

      it "creates a payee and a managed legal entity, then redirects with the payee selected" do
        expect do
          post :create, params: {
            event_id: event.slug,
            name: "Orpheus",
            email: "orpheus@hackclub.com",
            payee_entity_type: "person",
            manual: "true"
          }
        end.to change(Payee, :count).by(1).and change(LegalEntity, :count).by(1)

        payee = event.payees.last
        expect(payee.display_name).to eq("Orpheus")
        expect(payee.legal_entity).to be_present
        expect(payee.legal_entity.managing_event).to eq(event)
        expect(payee.legal_entity.entity_type).to eq("person")
        expect(response).to redirect_to(
          new_event_payment_path(event_id: event.slug, payee_id: payee.hashid)
        )
      end

      it "rejects a missing recipient type without creating anything" do
        expect do
          post :create, params: {
            event_id: event.slug,
            name: "Orpheus",
            email: "orpheus@hackclub.com",
            payee_entity_type: "",
            manual: "true"
          }
        end.to change(Payee, :count).by(0).and change(LegalEntity, :count).by(0)

        expect(response).to redirect_to(
          new_event_payment_path(event_id: event.slug)
        )
      end
    end

    context "on the contractor (non-manual) path" do
      it "creates a payee without a legal entity" do
        expect do
          post :create, params: {
            event_id: event.slug,
            name: "Orpheus",
            email: "orpheus@hackclub.com"
          }
        end.to change(Payee, :count).by(1).and change(LegalEntity, :count).by(0)

        payee = event.payees.last
        expect(payee.legal_entity).to be_nil
        expect(response).to redirect_to(
          new_event_payment_path(event_id: event.slug, payee_id: payee.hashid)
        )
      end
    end
  end

  describe "GET #index" do
    render_views

    let(:user) { create(:user) }
    let(:event) { create(:event, organizers: [user]) }

    before do
      Flipper.enable(:payments_contractors_refresh_2026_06_26, event)
      create_session(user, verified: true)
    end

    it "does not show the selected recipient in unrelated search results" do
      selected = create(:payee, event:, display_name: "Orpheus", email: "orpheus@hackclub.com", legal_entity: nil)

      get :index, params: { event_id: event.slug, payee_id: selected.hashid, q: "Heidi" }

      expect(response.body).not_to include("Select Orpheus")
      expect(response.body).to include("No recipients match")
    end

    it "says which business a linked managed recipient is paid as" do
      recipient = create(:user)
      business = create(:legal_entity, :business, name: "Acme LLC", users: [recipient])
      managed = create(:legal_entity, :person, managing_event: event)
      create(:payee, event:, legal_entity: managed, display_name: "Heidi", email: recipient.email)
      managed.link_tax_legal_entity!(business)

      get :index, params: { event_id: event.slug }

      expect(response.body).to include("Paid to <strong>Acme LLC</strong> (business)")
      expect(response.body).to include("Select Heidi, paid to Acme LLC")
    end

    # Its name and type are only what the organizer typed in.
    it "doesn't say a managed recipient the recipient hasn't linked is paid as a business" do
      managed = create(:legal_entity, :business, managing_event: event, name: "Orpheus Co")
      create(:payee, event:, legal_entity: managed, display_name: "Orpheus Co", email: "orpheus@hackclub.com")

      get :index, params: { event_id: event.slug }

      expect(response.body).to include("Orpheus Co")
      expect(response.body).not_to include("Paid to")
    end
  end

  describe "GET #check_email" do
    let(:user) { create(:user) }
    let(:event) { create(:event, organizers: [user]) }

    before do
      Flipper.enable(:payments_contractors_refresh_2026_06_26, event)
      create_session(user, verified: true)
    end

    it "flags an existing recipient with the same email" do
      payee = create(:payee, event:, display_name: "Orpheus", email: "orpheus@hackclub.com", legal_entity: nil)

      get :check_email, params: { event_id: event.slug, email: "Orpheus@Hackclub.com" }

      body = response.parsed_body
      expect(body["duplicate"]).to be(true)
      expect(body["payees"].length).to eq(1)
      expect(body["payees"].first["name"]).to eq("Orpheus")
      expect(body["payees"].first["select_url"]).to eq(
        new_event_payment_path(event_id: event.slug, payee_id: payee.hashid)
      )
    end

    it "builds a contractor select url when destination is contractors" do
      payee = create(:payee, event:, email: "orpheus@hackclub.com", legal_entity: nil)

      get :check_email, params: { event_id: event.slug, email: "orpheus@hackclub.com", destination: "contractors" }

      expect(response.parsed_body["payees"].first["select_url"]).to eq(
        new_event_payroll_position_path(event_id: event.slug, payee_id: payee.hashid)
      )
    end

    it "does not flag when no recipient matches" do
      get :check_email, params: { event_id: event.slug, email: "nobody@hackclub.com" }

      expect(response.parsed_body).to eq({ "duplicate" => false, "payees" => [] })
    end

    it "labels managed recipients" do
      legal_entity = create(:legal_entity, managing_event: event)
      create(:payee, event:, email: "orpheus@hackclub.com", legal_entity:)

      get :check_email, params: { event_id: event.slug, email: "orpheus@hackclub.com" }

      expect(response.parsed_body["payees"].first["managed"]).to be(true)
    end

    it "returns the five most recent matches" do
      7.times { |i| create(:payee, event:, display_name: "Recipient #{i}", email: "orpheus@hackclub.com", legal_entity: nil, created_at: i.minutes.ago) }

      get :check_email, params: { event_id: event.slug, email: "orpheus@hackclub.com" }

      expect(response.parsed_body["payees"].map { |payee| payee["name"] }).to eq(
        ["Recipient 0", "Recipient 1", "Recipient 2", "Recipient 3", "Recipient 4"]
      )
    end

    it "ignores recipients belonging to another organization" do
      create(:payee, event: create(:event), email: "orpheus@hackclub.com", legal_entity: nil)

      get :check_email, params: { event_id: event.slug, email: "orpheus@hackclub.com" }

      expect(response.parsed_body["duplicate"]).to be(false)
    end

    it "ignores archived recipients" do
      create(:payee, event:, email: "orpheus@hackclub.com", legal_entity: nil, archived_at: Time.current)

      get :check_email, params: { event_id: event.slug, email: "orpheus@hackclub.com" }

      expect(response.parsed_body["duplicate"]).to be(false)
    end

    it "returns no duplicate for a blank email" do
      get :check_email, params: { event_id: event.slug, email: "" }

      expect(response.parsed_body).to eq({ "duplicate" => false, "payees" => [] })
    end

    it "does not expose recipients to a user outside the organization" do
      create(:payee, event:, email: "orpheus@hackclub.com", legal_entity: nil)
      create_session(create(:user), verified: true)

      get :check_email, params: { event_id: event.slug, email: "orpheus@hackclub.com" }

      expect(response).to have_http_status(:redirect)
      expect(response.body).not_to include("orpheus@hackclub.com")
    end

    it "does not expose recipients to a signed out user" do
      create(:payee, event:, email: "orpheus@hackclub.com", legal_entity: nil)
      cookies.delete(:session_token)

      get :check_email, params: { event_id: event.slug, email: "orpheus@hackclub.com" }

      expect(response).to have_http_status(:redirect)
      expect(response.body).not_to include("orpheus@hackclub.com")
    end
  end


  describe "linking a managed payee to the recipient's legal entity" do
    let(:user) { create(:user) }
    let(:event) { create(:event) }
    let(:managed) { create(:legal_entity, :person, managing_event: event) }
    let!(:payee) { create(:payee, event:, legal_entity: managed, email: user.email, display_name: "Orpheus") }

    before do
      allow(PaymentMailer).to receive(:with).and_return(double.as_null_object)
      create(:payment, payee:, purpose: "Stickers for the hackathon")
      create_session(user, verified: true)
    end

    describe "GET #choose_legal_entity" do
      render_views

      it "asks who's being paid, naming the payments it applies to" do
        get :choose_legal_entity, params: { id: payee.hashid }

        expect(response).to have_http_status(:ok)
        expect(response.body).to include("Stickers for the hackathon")
        expect(response.body).to include(event.name)
        expect(response.body).to include("reports payments to the IRS")
        expect(response.body).to include("Questions?")
        expect(response.body).to include(link_tax_legal_entity_payee_path(payee))
      end

      it "goes to the managed entity once it's linked" do
        managed.link_tax_legal_entity!(user.personal_legal_entity)

        get :choose_legal_entity, params: { id: payee.hashid }

        expect(response).to redirect_to(legal_entity_path(managed))
      end

      # Where "Start new tax form" on such an entity ends up (Tax::FormsController#create).
      it "still asks when the managed entity has a completed form of its own, saying it'll be replaced" do
        create(:tax_form, :completed, :manual, legal_entity: managed, source: :manual)

        get :choose_legal_entity, params: { id: payee.hashid }

        expect(response).to have_http_status(:ok)
        expect(response.body).to include(link_tax_legal_entity_payee_path(payee))
        expect(response.body).to include("replaced by the tax information of whoever you choose")
      end

      it "says a banned entity is banned instead of offering it" do
        create(:legal_entity, :business, name: "Acme", users: [user], banned_reason: "Fraud")

        get :choose_legal_entity, params: { id: payee.hashid }

        expect(response.body).to include("This legal entity is banned from receiving payments.")
        expect(response.body).not_to include("It&#39;s for Acme")
      end

      it "shows anyone but the recipient the page without letting them choose" do
        create_session(create(:user, :make_auditor), verified: true)

        get :choose_legal_entity, params: { id: payee.hashid }

        expect(response).to have_http_status(:ok)
        expect(response.body).to include("can choose who's being paid")
        expect(response.body).not_to include(link_tax_legal_entity_payee_path(payee))
      end

      it "warns that a tax form started on the managed entity will be discarded" do
        create(:tax_form, :manual, legal_entity: managed, source: :manual)

        get :choose_legal_entity, params: { id: payee.hashid }

        expect(response.body).to include("You started a tax form for payments from")
      end
    end

    describe "PATCH #update" do
      let(:organizer) { create(:user) }

      before do
        create(:organizer_position, user: organizer, event:, role: :manager)
        create_session(organizer, verified: true)
      end

      it "lets the organizer fix the email before the recipient links" do
        patch :update, params: { event_id: event.slug, id: payee.hashid, payee: { email: "fixed@example.com" } }

        expect(payee.reload.email).to eq("fixed@example.com")
      end

      it "can't change the email once the recipient has linked it" do
        managed.link_tax_legal_entity!(user.personal_legal_entity)

        patch :update, params: { event_id: event.slug, id: payee.hashid, payee: { email: "someone-else@example.com" } }

        expect(payee.reload.email).to eq(user.email)
        expect(flash[:error]).to include("cannot change")
      end
    end

    describe "POST #link_tax_legal_entity" do
      it "links the managed entity to the chosen entity" do
        business = create(:legal_entity, :business, name: "Acme", users: [user])

        post :link_tax_legal_entity, params: { id: payee.hashid, legal_entity_id: business.id }

        expect(managed.reload.tax_legal_entity).to eq(business)
        expect(managed.entity_type).to eq("business")
        expect(payee.reload.legal_entity).to eq(managed)
        expect(response).to redirect_to(legal_entity_path(managed))
        expect(flash[:success]).to eq("Got it. Payments from #{event.name} will be reported under Acme's tax information.")
      end

      it "goes back to the contract the recipient is onboarding for once linking was all it needed" do
        create(:tax_form, :completed, legal_entity: user.personal_legal_entity, tin_verified: true)
        position = create(:payroll_position, payee:, aasm_state: "onboarding")
        allow_any_instance_of(Payroll::Position).to receive(:refresh_onboarding_state!)

        post :link_tax_legal_entity, params: { id: payee.hashid, legal_entity_id: user.personal_legal_entity.id }

        expect(response).to redirect_to(onboarding_payroll_position_path(position))
        expect(flash[:success]).to include("reported under your own tax information")
      end

      context "when a payment already went out under the managed entity" do
        let!(:sent) { create(:payment, payee:).tap { |payment| payment.update_columns(aasm_state: "sent", sent_at: Time.current) } }

        it "replaces it with a linked one when its type would change" do
          business = create(:legal_entity, :business, name: "Acme", users: [user])

          post :link_tax_legal_entity, params: { id: payee.hashid, legal_entity_id: business.id }

          replacement = business.linked_managed_legal_entities.sole
          expect(response).to redirect_to(legal_entity_path(replacement))
          expect(managed.reload).to be_archived
          expect(managed).to have_attributes(entity_type: "person", tax_legal_entity: nil)
          expect(replacement).to have_attributes(entity_type: "business", managing_event: event, archived_at: nil)
          # Sent under the old type, so it stays there; the pending one moves.
          expect(sent.reload.legal_entity).to eq(managed)
          expect(Payment.find_by!(purpose: "Stickers for the hackathon").legal_entity).to eq(replacement)
        end

        it "links it in place when its type stays the same" do
          post :link_tax_legal_entity, params: { id: payee.hashid, legal_entity_id: user.personal_legal_entity.id }

          expect(response).to redirect_to(legal_entity_path(managed))
          expect(managed.reload.tax_legal_entity).to eq(user.personal_legal_entity)
          expect(managed).not_to be_archived
        end
      end

      context "when the managed entity has a completed form of its own" do
        it "links in place over it when its TIN is the chosen entity's" do
          managed.update!(tin_hash: "abc")
          user.personal_legal_entity.update!(tin_hash: "abc")
          create(:tax_form, :completed, :manual, legal_entity: managed, source: :manual, tin_hash: "abc")

          post :link_tax_legal_entity, params: { id: payee.hashid, legal_entity_id: user.personal_legal_entity.id }

          expect(managed.reload.tax_legal_entity).to eq(user.personal_legal_entity)
          expect(managed).not_to be_archived
        end

        it "replaces it with a linked one when its TIN isn't the chosen entity's, leaving its sent payments under the old TIN" do
          managed.update!(tin_hash: "abc")
          own_form = create(:tax_form, :completed, :manual, legal_entity: managed, source: :manual, tin_hash: "abc")
          sent = create(:payment, payee:).tap { |payment| payment.update_columns(aasm_state: "sent", sent_at: Time.current) }

          post :link_tax_legal_entity, params: { id: payee.hashid, legal_entity_id: user.personal_legal_entity.id }

          replacement = user.personal_legal_entity.linked_managed_legal_entities.sole
          expect(response).to redirect_to(legal_entity_path(replacement))
          expect(managed.reload).to be_archived
          expect(managed).to have_attributes(tin_hash: "abc", tax_legal_entity: nil)
          expect(own_form.reload.legal_entity).to eq(managed)
          expect(sent.reload.legal_entity).to eq(managed)
          expect(Payment.find_by!(purpose: "Stickers for the hackathon").legal_entity).to eq(replacement)
        end
      end

      it "carries the recipient's electronic consent answer over to the entity they choose" do
        managed.update!(electronic_consent: false, electronic_consent_at: 1.day.ago)

        post :link_tax_legal_entity, params: { id: payee.hashid, legal_entity_id: user.personal_legal_entity.id }

        expect(user.personal_legal_entity.reload.electronic_consent).to be(false)
      end

      # As when two tabs submit at once: both pass the checks made before
      # locking, and the second must not replace what the first linked.
      it "refuses to replace a managed entity that was linked after the checks before locking" do
        create(:payment, payee:).update_columns(aasm_state: "sent", sent_at: Time.current)
        managed.link_tax_legal_entity!(user.personal_legal_entity)
        business = create(:legal_entity, :business, name: "Acme", users: [user])
        allow_any_instance_of(LegalEntity).to receive(:can_link_tax_legal_entity?).and_return(true)
        allow_any_instance_of(PayeePolicy).to receive(:link_tax_legal_entity?).and_return(true)

        post :link_tax_legal_entity, params: { id: payee.hashid, legal_entity_id: business.id }

        expect(managed.reload.tax_legal_entity).to eq(user.personal_legal_entity)
        expect(managed).not_to be_archived
        expect(business.linked_managed_legal_entities).to be_empty
        expect(flash[:error]).to include("already takes its tax information")
      end

      # As when the organizer changes the payee's email after the recipient's
      # checks pass: the replacement would carry the new email over, linked to
      # the old recipient's tax information.
      it "refuses to replace a managed entity whose payee's email is no longer the recipient's" do
        sent = create(:payment, payee:).tap { |payment| payment.update_columns(aasm_state: "sent", sent_at: Time.current) }
        business = create(:legal_entity, :business, name: "Acme", users: [user])
        allow_any_instance_of(PayeePolicy).to receive(:link_tax_legal_entity?).and_return(true)
        payee.update_columns(email: "someone-else@example.com")

        post :link_tax_legal_entity, params: { id: payee.hashid, legal_entity_id: business.id }

        expect(managed.reload).not_to be_archived
        expect(managed.tax_legal_entity).to be_nil
        expect(business.linked_managed_legal_entities).to be_empty
        expect(sent.reload.legal_entity).to eq(managed)
        expect(flash[:error]).to include("Contact us and we'll sort it out")
      end

      context "when the managed entity is banned" do
        before { managed.update!(banned_reason: "Fraud") }

        it "refuses to link it, so its ban doesn't spread to the recipient's own entity" do
          post :link_tax_legal_entity, params: { id: payee.hashid, legal_entity_id: user.personal_legal_entity.id }

          expect(managed.reload.tax_legal_entity).to be_nil
          expect(response).to redirect_to(legal_entity_path(managed))
          expect(flash[:error]).to include("have been banned")
          expect(user.personal_legal_entity).not_to be_tin_banned
        end

        it "refuses to replace it either" do
          create(:payment, payee:).update_columns(aasm_state: "sent", sent_at: Time.current)
          business = create(:legal_entity, :business, name: "Acme", users: [user])

          post :link_tax_legal_entity, params: { id: payee.hashid, legal_entity_id: business.id }

          expect(managed.reload).not_to be_archived
          expect(business.linked_managed_legal_entities).to be_empty
        end

        it "doesn't offer the choice" do
          get :choose_legal_entity, params: { id: payee.hashid }

          expect(response).to redirect_to(legal_entity_path(managed))
        end
      end

      it "refuses an entity that isn't the recipient's" do
        stranger_le = create(:user).personal_legal_entity

        post :link_tax_legal_entity, params: { id: payee.hashid, legal_entity_id: stranger_le.id }

        expect(managed.reload.tax_legal_entity).to be_nil
      end

      it "refuses a banned entity" do
        business = create(:legal_entity, :business, name: "Acme", users: [user], banned_reason: "Fraud")

        post :link_tax_legal_entity, params: { id: payee.hashid, legal_entity_id: business.id }

        expect(managed.reload.tax_legal_entity).to be_nil
        expect(response).to redirect_to(choose_legal_entity_payee_path(payee))
        expect(flash[:error]).to eq("This legal entity is banned.")
      end

      it "refuses anyone but the recipient" do
        create_session(create(:user), verified: true)

        post :link_tax_legal_entity, params: { id: payee.hashid, legal_entity_id: user.personal_legal_entity.id }

        expect(managed.reload.tax_legal_entity).to be_nil
      end

      it "can't relink once linked" do
        managed.link_tax_legal_entity!(user.personal_legal_entity)
        business = create(:legal_entity, :business, name: "Acme", users: [user])

        post :link_tax_legal_entity, params: { id: payee.hashid, legal_entity_id: business.id }

        expect(managed.reload.tax_legal_entity).to eq(user.personal_legal_entity)
      end
    end
  end
end
