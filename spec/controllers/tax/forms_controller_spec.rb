# frozen_string_literal: true

require "rails_helper"

RSpec.describe Tax::FormsController do
  include SessionSupport

  describe "download" do
    it "is unavailable, without contacting TaxBandits" do
      user = create(:user)
      create_session(user, verified: true)
      form = create(:tax_form, :completed, legal_entity: user.personal_legal_entity)
      expect(TaxbanditsService).not_to receive(:get_submission)

      get :download, params: { id: form.hashid }

      expect(response).to redirect_to(legal_entity_path(form.legal_entity))
      expect(flash[:error]).to include("temporarily unavailable")
    end
  end

  describe "a discarded form" do
    let(:user) { create(:user) }
    let(:form) { create(:tax_form, :sent, legal_entity: user.personal_legal_entity, aasm_state: :discarded) }

    before { create_session(user, verified: true) }

    [:show, :completed, :download].each do |action|
      it "redirects #{action} to the legal entity, without contacting TaxBandits" do
        expect(TaxbanditsService).not_to receive(:get_submission)
        expect(TaxbanditsService).not_to receive(:get_status)

        get action, params: { id: form.hashid }

        expect(response).to redirect_to(legal_entity_path(form.legal_entity))
        expect(flash[:error]).to be_nil
      end
    end
  end

  describe "create" do
    def authorized_legal_entity(sudo_mode: false)
      user = create(:user)
      Flipper.enable(:sudo_mode_2015_07_21, user) if sudo_mode
      create_session(user, verified: true)
      user.personal_legal_entity
    end

    it "refuses to start a tax form when nothing requires one" do
      legal_entity = authorized_legal_entity

      expect {
        post :create, params: { legal_entity_id: legal_entity.hashid }
      }.not_to(change { legal_entity.tax_forms.count })

      expect(response).to redirect_to(legal_entity_path(legal_entity))
      expect(flash[:error]).to eq "You don't need to submit a tax form right now"
    end

    it "starts a tax form when a pending payment requires one" do
      legal_entity = authorized_legal_entity
      payee = create(:payee, legal_entity:)
      allow(PaymentMailer).to receive(:with).and_return(double.as_null_object)
      create(:payment, payee:, amount_cents: 100_000, classification: :general_services)

      expect {
        post :create, params: { legal_entity_id: legal_entity.hashid }
      }.to change { legal_entity.tax_forms.count }.by(1)

      expect(response).to redirect_to(tax_form_path(legal_entity.tax_forms.last))
    end

    it "requires sudo mode to start a tax form" do
      legal_entity = authorized_legal_entity(sudo_mode: true)
      payee = create(:payee, legal_entity:)
      create(:payroll_position, payee:, aasm_state: "onboarding")

      travel(3.hours)

      expect {
        post :create, params: { legal_entity_id: legal_entity.hashid }
      }.not_to(change { legal_entity.tax_forms.count })

      expect(response).to have_http_status(:unauthorized)
    end

    it "doesn't ask for sudo mode when no tax form would be started" do
      legal_entity = authorized_legal_entity(sudo_mode: true)

      travel(3.hours)

      post :create, params: { legal_entity_id: legal_entity.hashid }

      expect(response).to redirect_to(legal_entity_path(legal_entity))
    end

    it "starts a tax form for a contractor mid-onboarding, even with no qualifying payment" do
      legal_entity = authorized_legal_entity
      payee = create(:payee, legal_entity:)
      create(:payroll_position, payee:, aasm_state: "onboarding")

      expect {
        post :create, params: { legal_entity_id: legal_entity.hashid }
      }.to change { legal_entity.tax_forms.count }.by(1)
    end

    context "for a managed legal entity" do
      let_it_be(:user) { create(:user) }
      let_it_be(:event) { create(:event) }
      let_it_be(:managed) { create(:legal_entity, :person, managing_event: event) }
      let!(:payee) { create(:payee, event:, legal_entity: managed, email: user.email) }

      before do
        create_session(user, verified: true)
        allow(PaymentMailer).to receive(:with).and_return(double.as_null_object)
        create(:payment, payee:)
      end

      it "sends the payee to choose who's being paid instead of starting a form" do
        expect {
          post :create, params: { legal_entity_id: managed.hashid }
        }.not_to change(Tax::Form, :count)

        expect(response).to redirect_to(choose_legal_entity_payee_path(payee))
      end

      it "sends a linked payee to the entity they linked" do
        managed.link_tax_legal_entity!(user.personal_legal_entity)

        expect {
          post :create, params: { legal_entity_id: managed.hashid }
        }.not_to change(Tax::Form, :count)

        expect(response).to redirect_to(legal_entity_path(user.personal_legal_entity))
      end

      it "returns the payee to the managed entity once the form it was waiting on is done" do
        managed.link_tax_legal_entity!(user.personal_legal_entity)
        form = create(:tax_form, :completed, legal_entity: user.personal_legal_entity, external_service: :manual)
        allow_any_instance_of(LegalEntity).to receive(:refresh_pending_contractors_payments!)
        user.personal_legal_entity.update!(electronic_consent: true)

        get :completed, params: { id: form.hashid }

        expect(response).to redirect_to(legal_entity_path(managed))
      end

      context "when a co-owner of the business is paid through it too" do
        let_it_be(:co_owner) { create(:user) }
        let_it_be(:business) { create(:legal_entity, :business, name: "Acme", users: [user, co_owner]) }
        let_it_be(:co_owner_managed) { create(:legal_entity, :business, managing_event: event) }
        let!(:co_owner_payee) { create(:payee, event:, legal_entity: co_owner_managed, email: co_owner.email) }
        let(:form) { create(:tax_form, :completed, legal_entity: business, external_service: :manual) }

        before do
          create(:payment, payee: co_owner_payee)
          co_owner_managed.link_tax_legal_entity!(business)
          allow_any_instance_of(LegalEntity).to receive(:refresh_pending_contractors_payments!)
          business.update!(electronic_consent: true)
        end

        it "doesn't send the user to the co-owner's managed entity" do
          get :completed, params: { id: form.hashid }

          expect(response).to redirect_to(legal_entity_path(business))
        end

        it "still sends the user to their own managed entity" do
          managed.link_tax_legal_entity!(business)

          get :completed, params: { id: form.hashid }

          expect(response).to redirect_to(legal_entity_path(managed))
        end
      end
    end
  end

  describe "electronic consent" do
    render_views

    let(:user) { create(:user) }
    let(:legal_entity) { user.personal_legal_entity }
    let(:form) { create(:tax_form, :completed, legal_entity:) }

    before { create_session(user, verified: true) }

    it "requires acknowledgement only for electronic delivery" do
      get :electronic_consent, params: { id: form.hashid }

      expect(response).to have_http_status(:ok)
      choices = Nokogiri::HTML5(response.body).at_css("form[action='#{electronic_consent_tax_form_path(form)}']")
      expect(choices.at_css("input[name='consent_acknowledgement'][required]")).to be_present
      expect(choices.at_css("button[name='electronic_consent'][value='true']:not([formnovalidate])").text).to eq("Consent to electronic delivery")
      expect(choices.at_css("button[name='electronic_consent'][value='false'][formnovalidate]").text).to eq("Mail me paper copies")
    end

    it "records consent" do
      freeze_time do
        post :update_electronic_consent, params: { id: form.hashid, electronic_consent: "true" }

        expect(response).to redirect_to(legal_entity_path(legal_entity))
        expect(legal_entity.reload.electronic_consent).to be(true)
        expect(legal_entity.electronic_consent_at).to eq(Time.current)
      end
    end

    it "records a refusal" do
      post :update_electronic_consent, params: { id: form.hashid, electronic_consent: "false" }

      expect(response).to redirect_to(legal_entity_path(legal_entity))
      expect(legal_entity.reload.electronic_consent).to be(false)
      expect(legal_entity.electronic_consent_at).to be_present
    end

    it "doesn't let other users consent on the recipient's behalf" do
      create_session(create(:user), verified: true)

      post :update_electronic_consent, params: { id: form.hashid, electronic_consent: "false" }

      expect(legal_entity.reload.electronic_consent).to be_nil
    end
  end
end
