# frozen_string_literal: true

require "rails_helper"

RSpec.describe LegalEntitiesController do
  include SessionSupport

  let(:user) { create(:user) }
  let(:legal_entity) { create(:legal_entity, :business, name: "Acme", tin_hash: "abc") }

  before do
    legal_entity.users << user
    create_session(user, verified: true)
  end

  describe "GET #show for linked entities" do
    render_views

    let(:event) { create(:event, name: "Hack Club HQ") }
    let(:managed) { create(:legal_entity, :person, managing_event: event) }

    before do
      create(:payee, event:, legal_entity: managed, email: user.email)
      managed.link_tax_legal_entity!(user.personal_legal_entity)
    end

    it "tells the recipient on their own entity which organizations' payments also use it" do
      get :show, params: { id: user.personal_legal_entity.hashid }

      expect(response.body).to include("Also used for payments from Hack Club HQ")
      expect(response.body).to include(legal_entity_path(managed))
    end

    it "tells the recipient on the managed entity whose tax information its payments use" do
      get :show, params: { id: managed.hashid }

      expect(response.body).to include("Payments from Hack Club HQ are reported under")
      expect(response.body).to include("your own tax information")
      expect(response.body).not_to include("your personal legal entity")
    end

    it "doesn't push a payout method on the recipient's own entity when it's only lending its tax information" do
      get :show, params: { id: user.personal_legal_entity.hashid }

      expect(response.body).to include("You only need a payout method here if organizations")
      expect(response.body).not_to include("just add a payout method below")
    end

    it "points an archived managed entity to the one that replaced it" do
      replacement = create(:legal_entity, :person, managing_event: event)
      create(:payee, event:, legal_entity: replacement, email: user.email)
      managed.archive!

      get :show, params: { id: managed.hashid }

      expect(response.body).to include("now go through")
      expect(response.body).to include(legal_entity_path(replacement))
    end
  end

  describe "POST #replace on a linked managed entity" do
    let(:event) { create(:event) }
    let(:managed) { create(:legal_entity, :person, managing_event: event) }

    before do
      create(:payee, event:, legal_entity: managed, email: user.email)
      managed.link_tax_legal_entity!(user.personal_legal_entity)
    end

    # Its tax_forms are its linked entity's, so a form from there is found; the
    # switch belongs on that entity, not on the managed one.
    it "sends the recipient to the entity its tax information comes from, changing nothing" do
      personal_form = create(:tax_form, :completed, legal_entity: user.personal_legal_entity, entity_type: :person)

      post :replace, params: { id: managed.hashid, new_tax_form_id: personal_form.hashid }

      expect(response).to redirect_to(legal_entity_path(user.personal_legal_entity))
      expect(flash[:error]).to include("Update this tax information on")
      expect(managed.reload).not_to be_archived
      expect(personal_form.reload.legal_entity).to eq(user.personal_legal_entity)
    end
  end

  describe "POST #create_from_tax_form" do
    let!(:tax_form) do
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
    let!(:old_form) do
      create(:tax_form, :completed, legal_entity:, tin_hash: "abc", entity_type: :business)
    end
    let!(:new_form) do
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
      expect(new_le.tin_hash).to eq("def")
      expect(payout_method.reload.legal_entity).to eq(new_le)
      expect(response).to redirect_to(legal_entity_path(new_le))
    end

    it "keeps a ban on the old legal entity, so switching TIN doesn't lift it" do
      legal_entity.update!(banned_reason: "Fraud")

      post :replace, params: { id: legal_entity.hashid, new_tax_form_id: new_form.hashid }

      new_le = LegalEntity.find_by!(tin_hash: "def", archived_at: nil)
      expect(new_le.banned_reason).to eq("Fraud")
      expect(new_le).to be_tin_banned
    end

    it "archives every payee of the archived entity so no organization can pay it again" do
      payee = create(:payee, legal_entity:)

      post :replace, params: { id: legal_entity.hashid, new_tax_form_id: new_form.hashid }

      expect(payee.reload).to be_archived
    end

    context "with a managed legal entity linked to it" do
      let(:event) { create(:event) }
      let(:managed) { create(:legal_entity, :business, managing_event: event, name: "Acme (entered by org)") }
      let!(:managed_payee) { create(:payee, event:, legal_entity: managed, email: user.email, display_name: "Acme") }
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
        # The new entity already has the completed form and the payout method,
        # so the moved payment can go out straight away.
        expect_any_instance_of(Payment).to receive(:create_payment_attempt!)

        post :replace, params: { id: legal_entity.hashid, new_tax_form_id: new_form.hashid }

        new_le = new_form.reload.legal_entity
        new_managed = new_le.linked_managed_legal_entities.sole

        expect(managed.reload).to be_archived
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

      it "keeps a ban on it on its replacement" do
        managed.update_columns(banned_reason: "Fraud")

        post :replace, params: { id: legal_entity.hashid, new_tax_form_id: new_form.hashid }

        new_managed = new_form.reload.legal_entity.linked_managed_legal_entities.sole
        expect(new_managed.banned_reason).to eq("Fraud")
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
    let(:event) { create(:event) }
    let(:managed) { create(:legal_entity, :person, managing_event: event) }
    let!(:payee) { create(:payee, event:, legal_entity: managed, email: user.email) }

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

    it "replaces the managed entity with a linked one when payments already went out under its type" do
      sent = create(:payment, payee:).tap { |payment| payment.update_columns(aasm_state: "sent", sent_at: Time.current) }
      # A corporation needs no tax form, so the pending payment can go out.
      allow_any_instance_of(Payment).to receive(:create_payment_attempt!)

      post :create, params: { name: "Acme Inc.", entity_type: "corporation", payee_id: payee.id }

      business = LegalEntity.find_by!(name: "Acme Inc.")
      replacement = business.linked_managed_legal_entities.sole

      expect(response).to redirect_to(legal_entity_path(replacement))
      expect(managed.reload).to be_archived
      expect(managed).to have_attributes(entity_type: "person", tax_legal_entity: nil)
      expect(replacement.entity_type).to eq("corporation")
      expect(sent.reload.legal_entity).to eq(managed)
      expect(sent.requires_tax_form).to be(true)
    end

    # Goes through the same check as choosing an existing entity
    # (PayeesController#link_tax_legal_entity), and creates nothing if refused.
    it "refuses a banned entity without creating it" do
      # The business being created, not the managed entity (whose own ban is refused before this).
      allow_any_instance_of(LegalEntity).to receive(:tin_banned?) { |le| !le.managed? }

      expect {
        post :create, params: { name: "Acme Inc.", entity_type: "corporation", payee_id: payee.id }
      }.not_to change(LegalEntity, :count)

      expect(managed.reload.tax_legal_entity).to be_nil
      expect(response).to redirect_to(choose_legal_entity_payee_path(payee))
      expect(flash[:error]).to eq("This legal entity is banned.")
    end
  end
end
