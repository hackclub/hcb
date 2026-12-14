# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Admin::LegalEntities", type: :request do
  let(:admin) { create(:user, :make_admin) }
  let(:signed_in_user) { admin }

  let(:recipient) { create(:user) }
  let(:personal) { recipient.personal_legal_entity }
  let(:corporation) { create(:legal_entity, :business, entity_type: :corporation, name: "Acme Inc.", users: [recipient]) }
  let(:event) { create(:event) }
  let(:managed) { create(:legal_entity, :person, managing_event: event, name: "Orpheus") }
  let!(:payee) { create(:payee, event:, legal_entity: managed, email: recipient.email, display_name: "Orpheus") }
  let!(:payout_method) do
    managed.payout_methods.create!(
      details: LegalEntity::PayoutMethod::AchTransfer.create!(account_number: "87654321", routing_number: "021000021"),
      default: true
    )
  end

  before do
    session = create(:user_session, user: signed_in_user, verified: true, expiration_at: 1.hour.from_now)
    allow_any_instance_of(SessionsHelper).to receive(:find_current_session).and_return(session)
    allow(PaymentMailer).to receive(:with).and_return(double.as_null_object)

    managed.link_tax_legal_entity!(personal)
  end

  # A payment that already went out under the managed entity.
  def sent_payment
    @sent_payment ||= create(:payment, payee:).tap { |payment| payment.update_columns(aasm_state: "sent", sent_at: Time.current) }
  end

  describe "POST /admin/legal_entities/:id/relink" do
    it "archives the managed entity and replaces it with one linked to the right entity" do
      sent = sent_payment
      pending = create(:payment, payee:)
      # A corporation needs no tax form, so the pending payment can go out.
      allow_any_instance_of(Payment).to receive(:create_payment_attempt!)

      post relink_admin_legal_entity_path(managed.hashid), params: { tax_legal_entity_id: corporation.hashid }

      replacement = corporation.linked_managed_legal_entities.sole

      expect(response).to redirect_to(legal_entity_path(replacement))
      expect(managed.reload).to be_archived
      expect(managed.tax_legal_entity).to eq(personal)
      expect(payee.reload).to be_archived
      expect(replacement).to have_attributes(name: "Orpheus", managing_event: event, entity_type: "corporation", archived_at: nil)
      expect(replacement.payees.sole).to have_attributes(email: recipient.email, display_name: "Orpheus", archived_at: nil)
      expect(payout_method.reload.legal_entity).to eq(replacement)
      expect(pending.reload.legal_entity).to eq(replacement)
      # Already sent under the old link, so it stays reported under it.
      expect(sent.reload.legal_entity).to eq(managed)
    end

    it "links the replacement through LegalEntity#link_tax_legal_entity!, which copies the type and TIN" do
      personal.update!(tin_hash: "personal-tin")
      corporation.update!(tin_hash: "corporation-tin")
      expect(managed.reload.tin_hash).to eq("personal-tin")

      expect_any_instance_of(LegalEntity).to receive(:link_tax_legal_entity!).with(corporation).and_call_original

      post relink_admin_legal_entity_path(managed.hashid), params: { tax_legal_entity_id: corporation.hashid }

      expect(corporation.linked_managed_legal_entities.sole).to have_attributes(entity_type: "corporation", tin_hash: "corporation-tin")
    end

    it "keeps a ban on the managed entity on its replacement" do
      managed.update_columns(banned_reason: "Fraud")

      post relink_admin_legal_entity_path(managed.hashid), params: { tax_legal_entity_id: corporation.hashid }

      replacement = corporation.linked_managed_legal_entities.sole
      expect(replacement.banned_reason).to eq("Fraud")
      expect(replacement).to be_tin_banned
    end

    it "refuses an entity that isn't the recipient's" do
      stranger = create(:user).personal_legal_entity

      post relink_admin_legal_entity_path(managed.hashid), params: { tax_legal_entity_id: stranger.hashid }

      expect(response).to redirect_to(legal_entity_path(managed))
      expect(flash[:error]).to include("recipient's active legal entities")
      expect(managed.reload).not_to be_archived
    end

    it "refuses the entity it's already linked to" do
      post relink_admin_legal_entity_path(managed.hashid), params: { tax_legal_entity_id: personal.hashid }

      expect(flash[:error]).to include("already linked")
      expect(managed.reload).not_to be_archived
    end

    it "refuses an archived managed entity" do
      managed.archive!

      post relink_admin_legal_entity_path(managed.hashid), params: { tax_legal_entity_id: corporation.hashid }

      expect(flash[:error]).to include("Only an active managed legal entity")
      expect(corporation.linked_managed_legal_entities).to be_empty
    end

    it "stops requiring a tax form for pending payments relinked to a corporation, so they can go out" do
      pending = create(:payment, payee:)
      expect(pending.requires_tax_form).to be(true)
      expect(pending).to be_pending_legal_entity

      expect_any_instance_of(Payment).to receive(:create_payment_attempt!)

      post relink_admin_legal_entity_path(managed.hashid), params: { tax_legal_entity_id: corporation.hashid }

      expect(pending.reload.legal_entity).to eq(corporation.linked_managed_legal_entities.sole)
      expect(pending.requires_tax_form).to be(false)
    end

    it "starts requiring a tax form for pending payments relinked from a corporation to the recipient personally" do
      other_event = create(:event)
      managed_corp = create(:legal_entity, :business, entity_type: :corporation, managing_event: other_event, name: "Orpheus")
      corp_payee = create(:payee, event: other_event, legal_entity: managed_corp, email: recipient.email, display_name: "Orpheus")
      managed_corp.link_tax_legal_entity!(corporation)
      pending = create(:payment, payee: corp_payee).tap { |payment| payment.update_columns(aasm_state: "pending_legal_entity") }
      expect(pending.requires_tax_form).to be(false)

      post relink_admin_legal_entity_path(managed_corp.hashid), params: { tax_legal_entity_id: personal.hashid }

      pending.reload
      expect(pending.legal_entity.tax_legal_entity).to eq(personal)
      expect(pending.requires_tax_form).to be(true)
      # The recipient hasn't filed a form personally, so it waits for one.
      expect(pending).to be_pending_legal_entity
    end

    context "as an auditor" do
      let(:signed_in_user) { create(:user, :make_auditor) }

      it "isn't allowed" do
        post relink_admin_legal_entity_path(managed.hashid), params: { tax_legal_entity_id: corporation.hashid }

        expect(response).to redirect_to(root_path)
        expect(managed.reload).not_to be_archived
      end
    end
  end

  describe "POST /admin/legal_entities/:id/move_payment" do
    let(:sent) { sent_payment }

    before do
      sent
      post relink_admin_legal_entity_path(managed.hashid), params: { tax_legal_entity_id: corporation.hashid }
    end

    let(:replacement) { corporation.linked_managed_legal_entities.sole }

    it "moves a sent payment onto the managed entity that replaced it" do
      expect(sent.requires_tax_form).to be(true)

      post move_payment_admin_legal_entity_path(managed.hashid), params: { payment_id: sent.hashid, destination_legal_entity_id: replacement.hashid }

      expect(response).to redirect_to(legal_entity_path(managed))
      expect(sent.reload.payee).to eq(replacement.payees.sole)
      expect(sent).to be_sent
      # Payments to a corporation don't need a tax form.
      expect(sent.requires_tax_form).to be(false)
    end

    it "refuses a payment that hasn't gone out" do
      # Stuck on the archived entity, so never sent.
      pending = create(:payment, payee:)

      post move_payment_admin_legal_entity_path(managed.hashid), params: { payment_id: pending.hashid, destination_legal_entity_id: replacement.hashid }

      expect(flash[:error]).to be_present
      expect(pending.reload.legal_entity).to eq(managed)
    end

    it "refuses a destination paying someone else" do
      other = create(:legal_entity, :person, managing_event: event)
      create(:payee, event:, legal_entity: other, email: "someone@example.com")

      post move_payment_admin_legal_entity_path(managed.hashid), params: { payment_id: sent.hashid, destination_legal_entity_id: other.hashid }

      expect(flash[:error]).to be_present
      expect(sent.reload.legal_entity).to eq(managed)
    end

    it "refuses to move off an active managed entity" do
      post move_payment_admin_legal_entity_path(replacement.hashid), params: { payment_id: sent.hashid, destination_legal_entity_id: managed.hashid }

      expect(flash[:error]).to include("archived managed legal entity")
      expect(sent.reload.legal_entity).to eq(managed)
    end
  end

  describe "admin tools on the legal entity page" do
    it "offers to relink a linked managed entity" do
      corporation

      get legal_entity_path(managed.hashid)

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("Relink")
      expect(response.body).to include("Acme Inc.")
    end

    it "offers to move the sent payments of a replaced managed entity" do
      sent_payment
      post relink_admin_legal_entity_path(managed.hashid), params: { tax_legal_entity_id: corporation.hashid }

      get legal_entity_path(managed.hashid)

      expect(response).to have_http_status(:ok)
      expect(response.body).to include(sent_payment.purpose)
      expect(response.body).to include("Move")
    end
  end
end
