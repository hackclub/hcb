# frozen_string_literal: true

require "rails_helper"

RSpec.describe PayeesController do
  include SessionSupport

  describe "POST #create" do
    let_it_be(:user) { create(:user) }
    let_it_be(:event) { create(:event, organizers: [user]) }

    before do
      Flipper.enable(:payments_contractors_refresh_2026_06_26, event)
      create_session(user, verified: true)
    end

    context "on the manual path" do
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

      it "says what's wrong in the same words as editing a recipient does" do
        [{}, { manual: "true", payee_entity_type: "person" }].each do |path|
          expect { post :create, params: { event_id: event.slug, name: " ", email: "orpheus@hackclub.com", **path } }
            .not_to change(Payee, :count)

          expect(flash[:error]).to eq("Name can't be blank")
        end
      end
    end
  end

  describe "GET #index" do
    render_views

    let_it_be(:user) { create(:user) }
    let_it_be(:event) { create(:event, organizers: [user]) }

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
  end

  describe "GET #check_email" do
    let_it_be(:user) { create(:user) }
    let_it_be(:event) { create(:event, organizers: [user]) }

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
    let_it_be(:user) { create(:user) }
    # Named explicitly: the page HTML-escapes the name, so a generated one with
    # an apostrophe would not match `include(event.name)`.
    let_it_be(:event) { create(:event, name: "Payee Linking Test Org") }
    let_it_be(:managed) { create(:legal_entity, :person, managing_event: event) }
    let_it_be(:payee) { create(:payee, event:, legal_entity: managed, email: user.email, display_name: "Orpheus") }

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
        expect(response.body).to include(%(name="legal_entity_id" value="#{user.personal_legal_entity.hashid}"))
      end

      it "goes to the managed entity once it's linked" do
        managed.link_tax_legal_entity!(user.personal_legal_entity)

        get :choose_legal_entity, params: { id: payee.hashid }

        expect(response).to redirect_to(legal_entity_path(managed))
      end
    end

    describe "POST #link_tax_legal_entity" do
      it "links the managed entity to the chosen entity" do
        business = create(:legal_entity, :business, name: "Acme", users: [user])

        post :link_tax_legal_entity, params: { id: payee.hashid, legal_entity_id: business.hashid }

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

        post :link_tax_legal_entity, params: { id: payee.hashid, legal_entity_id: user.personal_legal_entity.hashid }

        expect(response).to redirect_to(onboarding_payroll_position_path(position))
        expect(flash[:success]).to include("reported under your own tax information")
      end

      it "replaces the managed entity when its type would change after a payment went out" do
        sent = create(:payment, payee:).tap { |payment| payment.update_columns(aasm_state: "sent", sent_at: Time.current) }
        business = create(:legal_entity, :business, name: "Acme", users: [user])

        post :link_tax_legal_entity, params: { id: payee.hashid, legal_entity_id: business.hashid }

        replacement = business.linked_managed_legal_entities.sole
        expect(response).to redirect_to(legal_entity_path(replacement))
        expect(managed.reload).to be_archived
        expect(managed).to have_attributes(entity_type: "person", tax_legal_entity: nil)
        expect(replacement).to have_attributes(entity_type: "business", managing_event: event, archived_at: nil)
        expect(sent.reload.legal_entity).to eq(managed)
        expect(Payment.find_by!(purpose: "Stickers for the hackathon").legal_entity).to eq(replacement)
      end

      # Names weren't always required, and a managed entity is named after its payee.
      { "with a payment waiting" => true, "with nothing waiting" => false }.each do |description, waiting|
        it "replaces the managed entity of a payee whose name was saved blank, #{description}" do
          payee.update_columns(display_name: " ")
          managed.update_columns(name: " ")
          payee.payments.update_all(aasm_state: "canceled") unless waiting
          create(:payment, payee:).tap { |payment| payment.update_columns(aasm_state: "sent", sent_at: Time.current) }
          business = create(:legal_entity, :business, name: "Acme", users: [user])

          post :link_tax_legal_entity, params: { id: payee.hashid, legal_entity_id: business.hashid }

          replacement = business.linked_managed_legal_entities.sole
          expect(replacement.payees.sole).to have_attributes(display_name: "Acme", email: payee.email)
        end
      end

      it "keeps sent payments on a replaced entity in the recipient's TIN group" do
        sent = create(:payment, payee:).tap { |payment| payment.update_columns(aasm_state: "sent", sent_at: Time.current) }
        business = create(:legal_entity, :business, name: "Acme", users: [user], tin_hash: "acme-tin")

        post :link_tax_legal_entity, params: { id: payee.hashid, legal_entity_id: business.hashid }

        expect(managed.reload).to have_attributes(tin_hash: "acme-tin", tax_legal_entity: nil)
        expect(managed.replaced_by).to eq(business.linked_managed_legal_entities.sole)
        expect(business.tax_identification_number.payments).to include(sent)
      end

      it "counts sent payments on a replaced entity before the recipient has a TIN, and hands it the TIN once set" do
        sent = create(:payment, payee:).tap { |payment| payment.update_columns(aasm_state: "sent", sent_at: Time.current) }
        business = create(:legal_entity, :business, name: "Acme", users: [user])

        post :link_tax_legal_entity, params: { id: payee.hashid, legal_entity_id: business.hashid }

        replacement = business.linked_managed_legal_entities.sole
        expect(managed.reload).to have_attributes(tin_hash: nil, tax_legal_entity: nil, replaced_by: replacement)
        expect(business.tax_identification_number.payments).to include(sent)

        business.update!(tin_hash: "acme-tin")

        expect(replacement.reload.tin_hash).to eq("acme-tin")
        expect(managed.reload.tin_hash).to eq("acme-tin")
        expect(business.reload.tax_identification_number.payments).to include(sent)
      end

      it "replaces the managed entity when its own TIN isn't the chosen entity's" do
        managed.update!(tin_hash: "abc")
        own_form = create(:tax_form, :completed, :manual, legal_entity: managed, source: :manual, tin_hash: "abc")

        post :link_tax_legal_entity, params: { id: payee.hashid, legal_entity_id: user.personal_legal_entity.hashid }

        replacement = user.personal_legal_entity.linked_managed_legal_entities.sole
        expect(response).to redirect_to(legal_entity_path(replacement))
        expect(managed.reload).to be_archived
        expect(managed).to have_attributes(tin_hash: "abc", tax_legal_entity: nil)
        expect(own_form.reload.legal_entity).to eq(managed)
        expect(Payment.find_by!(purpose: "Stickers for the hackathon").legal_entity).to eq(replacement)
      end

      it "refuses to link a banned managed entity" do
        managed.update!(banned_reason: "Fraud")

        post :link_tax_legal_entity, params: { id: payee.hashid, legal_entity_id: user.personal_legal_entity.hashid }

        expect(managed.reload.tax_legal_entity).to be_nil
        expect(response).to redirect_to(legal_entity_path(managed))
        expect(user.personal_legal_entity).not_to be_tin_banned
      end

      it "refuses an entity that isn't the recipient's" do
        stranger_le = create(:user).personal_legal_entity

        post :link_tax_legal_entity, params: { id: payee.hashid, legal_entity_id: stranger_le.hashid }

        expect(managed.reload.tax_legal_entity).to be_nil
      end

      it "refuses a banned entity" do
        business = create(:legal_entity, :business, name: "Acme", users: [user], banned_reason: "Fraud")

        post :link_tax_legal_entity, params: { id: payee.hashid, legal_entity_id: business.hashid }

        expect(managed.reload.tax_legal_entity).to be_nil
        expect(response).to redirect_to(choose_legal_entity_payee_path(payee))
        expect(flash[:error]).to eq("This legal entity is banned.")
      end

      it "refuses anyone but the recipient" do
        create_session(create(:user), verified: true)

        post :link_tax_legal_entity, params: { id: payee.hashid, legal_entity_id: user.personal_legal_entity.hashid }

        expect(managed.reload.tax_legal_entity).to be_nil
      end

      it "can't relink once linked" do
        managed.link_tax_legal_entity!(user.personal_legal_entity)
        business = create(:legal_entity, :business, name: "Acme", users: [user])

        post :link_tax_legal_entity, params: { id: payee.hashid, legal_entity_id: business.hashid }

        expect(managed.reload.tax_legal_entity).to eq(user.personal_legal_entity)
      end
    end
  end
end
