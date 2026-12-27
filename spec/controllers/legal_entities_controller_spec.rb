# frozen_string_literal: true

require "rails_helper"

RSpec.describe LegalEntitiesController do
  include SessionSupport

  let_it_be(:user) { create(:user) }
  let_it_be(:legal_entity) { create(:legal_entity, :business, name: "Acme", tin_hash: "abc") }

  before do
    legal_entity.users << user
    create_session(user, verified: true)
  end

  describe "GET #show for linked entities" do
    render_views

    let_it_be(:event) { create(:event, name: "Hack Club HQ") }
    let_it_be(:managed) { create(:legal_entity, :person, managing_event: event) }

    before do
      create(:payee, event:, legal_entity: managed, email: user.email)
      managed.link_tax_legal_entity!(user.personal_legal_entity)
    end

    it "tells the recipient on their own entity which organizations' payments also use it" do
      get :show, params: { id: user.personal_legal_entity.hashid }

      expect(response.body).to include("Also used for payments from Hack Club HQ")
      expect(response.body).to include(legal_entity_path(managed))
    end

    it "doesn't show a co-owner of a business which organizations pay the other owners" do
      co_owner = create(:user)
      legal_entity.users << co_owner
      other_event = create(:event, name: "Secret Hackathon")
      co_owner_managed = create(:legal_entity, :business, managing_event: other_event)
      create(:payee, event: other_event, legal_entity: co_owner_managed, email: co_owner.email)
      co_owner_managed.link_tax_legal_entity!(legal_entity)

      get :show, params: { id: legal_entity.hashid }

      expect(response.body).not_to include("Secret Hackathon")
      expect(response.body).not_to include(legal_entity_path(co_owner_managed))
    end

    it "tells the recipient on the managed entity whose tax information its payments use" do
      get :show, params: { id: managed.hashid }

      expect(response.body).to include("Payments from Hack Club HQ are reported under")
      expect(response.body).to include("your own tax information")
    end
  end

  describe "POST #create_from_tax_form" do
    let_it_be(:tax_form) do
      create(:tax_form, :completed, legal_entity:, tin_hash: "def", entity_type: :business)
    end

    it "creates a legal entity for the new TIN" do
      post :create_from_tax_form, params: {
        new_tax_form_id: tax_form.hashid,
        old_le_id: legal_entity.hashid,
        name: "Acme Sub-organization"
      }

      new_le = LegalEntity.find_by(name: "Acme Sub-organization")

      expect(new_le).to be_present
      expect(new_le.tin_hash).to eq("def")
      expect(tax_form.reload.legal_entity).to eq(new_le)
      expect(response).to redirect_to(legal_entity_path(new_le))
    end

    it "moves payments that have not been sent yet onto the new legal entity" do
      payee = create(:payee, legal_entity:)
      pending = create(:payment, payee:, aasm_state: :pending_legal_entity)

      post :create_from_tax_form, params: {
        new_tax_form_id: tax_form.hashid,
        old_le_id: legal_entity.hashid,
        name: "Acme Sub-organization"
      }

      new_le = LegalEntity.find_by(name: "Acme Sub-organization")

      expect(pending.reload.payee.legal_entity).to eq(new_le)
    end

    it "refuses to move a legal entity the user does not belong to" do
      someone_else = create(:legal_entity, :business, tin_hash: "xyz")
      their_payee = create(:payee, legal_entity: someone_else)
      their_payment = create(:payment, payee: their_payee, aasm_state: :pending_legal_entity)

      post :create_from_tax_form, params: {
        new_tax_form_id: tax_form.hashid,
        old_le_id: someone_else.hashid,
        name: "Stolen"
      }

      expect(LegalEntity.find_by(name: "Stolen")).to be_nil
      expect(their_payment.reload.payee).to eq(their_payee)
    end

    it "refuses a tax form that has not finished processing" do
      unfinished = create(:tax_form, :sent, legal_entity:, tin_hash: nil)

      post :create_from_tax_form, params: {
        new_tax_form_id: unfinished.hashid,
        old_le_id: legal_entity.hashid,
        name: "Too Early"
      }

      expect(LegalEntity.find_by(name: "Too Early")).to be_nil
      expect(flash[:error]).to be_present
    end
  end

  describe "POST #replace" do
    let_it_be(:old_form) do
      create(:tax_form, :completed, legal_entity:, tin_hash: "abc", entity_type: :business)
    end
    let_it_be(:new_form) do
      create(:tax_form, :completed, legal_entity:, tin_hash: "def", entity_type: :business)
    end

    it "archives the old legal entity and carries the payout methods across" do
      payout_method = legal_entity.payout_methods.create!(
        details: LegalEntity::PayoutMethod::AchTransfer.create!(account_number: "12345678", routing_number: "021000021"),
        default: true
      )

      post :replace, params: { id: legal_entity.hashid, new_tax_form_id: new_form.hashid }

      new_le = LegalEntity.where.not(id: legal_entity.id).order(:id).last

      expect(legal_entity.reload).to be_archived
      expect(legal_entity.replaced_by).to eq(new_le)
      expect(new_le.tin_hash).to eq("def")
      expect(payout_method.reload.legal_entity).to eq(new_le)
      expect(response).to redirect_to(legal_entity_path(new_le))
    end

    it "archives every payee of the archived entity so no organization can pay it again" do
      payee = create(:payee, legal_entity:)

      post :replace, params: { id: legal_entity.hashid, new_tax_form_id: new_form.hashid }

      expect(payee.reload).to be_archived
    end

    context "with a managed legal entity linked to it" do
      let_it_be(:event) { create(:event) }
      let_it_be(:managed) { create(:legal_entity, :business, managing_event: event, name: "Acme (entered by org)") }
      let_it_be(:managed_payee) { create(:payee, event:, legal_entity: managed, email: user.email, display_name: "Acme") }
      let!(:managed_payout_method) do
        managed.payout_methods.create!(
          details: LegalEntity::PayoutMethod::AchTransfer.create!(account_number: "87654321", routing_number: "021000021"),
          default: true
        )
      end

      before do
        managed.link_tax_legal_entity!(legal_entity)
      end

      it "replaces it with a managed entity linked to the new entity" do
        pending_payment = create(:payment, payee: managed_payee, aasm_state: :pending_legal_entity)
        expect_any_instance_of(Payment).to receive(:create_payment_attempt!)

        post :replace, params: { id: legal_entity.hashid, new_tax_form_id: new_form.hashid }

        new_le = new_form.reload.legal_entity
        new_managed = new_le.linked_managed_legal_entities.sole

        expect(managed.reload).to be_archived
        expect(managed).to have_attributes(replaced_by: new_managed, tax_legal_entity: legal_entity, tin_hash: "abc")
        expect(managed_payee.reload).to be_archived
        expect(new_managed.managing_event).to eq(event)
        expect(new_managed.tin_hash).to eq("def")
        expect(new_managed.name).to eq("Acme (entered by org)")
        expect(managed_payout_method.reload.legal_entity).to eq(new_managed)
        expect(pending_payment.reload.payee.legal_entity).to eq(new_managed)
        expect(new_managed.payees.sole).to have_attributes(email: user.email, display_name: "Acme", archived_at: nil)
      end

      it "gives it a new payee even when nothing was pending" do
        post :replace, params: { id: legal_entity.hashid, new_tax_form_id: new_form.hashid }

        new_managed = new_form.reload.legal_entity.linked_managed_legal_entities.sole

        expect(new_managed.payees.sole).to have_attributes(email: user.email, archived_at: nil)
      end
    end

    it "refuses a tax form for a different kind of entity" do
      personal_form = create(:tax_form, :completed, legal_entity:, tin_hash: "ghi", entity_type: :person)

      post :replace, params: { id: legal_entity.hashid, new_tax_form_id: personal_form.hashid }

      expect(legal_entity.reload).not_to be_archived
      expect(flash[:error]).to be_present
      expect(response).to redirect_to(legal_entity_path(legal_entity))
    end
  end

  describe "POST #create for a managed payee" do
    let_it_be(:event) { create(:event) }
    let_it_be(:managed) { create(:legal_entity, :person, managing_event: event) }
    let_it_be(:payee) { create(:payee, event:, legal_entity: managed, email: user.email) }

    before do
      allow(PaymentMailer).to receive(:with).and_return(double.as_null_object)
      create(:payment, payee:)
    end

    it "creates the business and links the managed entity to it" do
      post :create, params: { name: "Acme Inc.", entity_type: "corporation", payee_id: payee.id }

      business = LegalEntity.find_by!(name: "Acme Inc.")

      expect(business.users).to contain_exactly(user)
      expect(managed.reload.tax_legal_entity).to eq(business)
      expect(managed.entity_type).to eq("corporation")
      expect(payee.reload.legal_entity).to eq(managed)
      expect(response).to redirect_to(legal_entity_path(managed))
    end
  end

  describe "GET #show" do
    render_views

    let_it_be(:payout_method) do
      legal_entity.payout_methods.create!(default: true, details: create(:wise_transfer_payout_method_details))
    end

    # The payout method is only discussed once the tax requirements are met
    before { allow_any_instance_of(LegalEntity).to receive(:payable?).and_return(true) }

    it "says payments are held while the default payout method is missing a date of birth" do
      payout_method.details.update!(recipient_birthday: nil)

      get :show, params: { id: legal_entity.hashid }

      expect(response.body).to include("Action needed:", "missing the recipient&#39;s date of birth", "Payments will be held")
      expect(response.body).not_to include("You're all set!")
    end

    it "says you're all set once the default payout method is ready" do
      get :show, params: { id: legal_entity.hashid }

      expect(response.body).to include("You're all set!")
      expect(response.body).not_to include("Action needed:")
    end

    it "renders the full page without a frame" do
      get :show, params: { id: legal_entity.hashid }

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("Payment information for Acme")
      expect(response.body).not_to include("turbo-frame id=\"legal_entity_#{legal_entity.hashid}\"")
    end

    it "wraps the details in a frame for the admin popover" do
      request.headers["Turbo-Frame"] = "legal_entity_#{legal_entity.hashid}"
      get :show, params: { id: legal_entity.hashid, frame: true }

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("turbo-frame id=\"legal_entity_#{legal_entity.hashid}\"")
    end
  end
end
