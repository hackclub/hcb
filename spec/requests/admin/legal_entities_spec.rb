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
      expect(managed.replaced_by).to eq(replacement)
      expect(payee.reload).to be_archived
      expect(replacement).to have_attributes(name: "Orpheus", managing_event: event, entity_type: "corporation", archived_at: nil)
      expect(replacement.payees.sole).to have_attributes(email: recipient.email, display_name: "Orpheus", archived_at: nil)
      expect(payout_method.reload.legal_entity).to eq(replacement)
      expect(pending.reload.legal_entity).to eq(replacement)
      expect(pending.requires_tax_form).to be(false)
      # Already sent under the old link, so it stays reported under it.
      expect(sent.reload.legal_entity).to eq(managed)
    end

    it "leaves the old entity reported under its old link" do
      personal.update!(tin_hash: nil)
      corporation.update!(tin_hash: "acme-tin")
      sent = sent_payment

      post relink_admin_legal_entity_path(managed.hashid), params: { tax_legal_entity_id: corporation.hashid }

      expect(managed.reload.tin_hash).to be_nil
      expect(personal.tax_identification_number.payments).to include(sent)
      expect(corporation.tax_identification_number.payments).not_to include(sent)
    end

    it "doesn't carry the wrongly linked entity's ban onto the replacement" do
      personal.update!(tin_hash: "wrong-tin", banned_reason: "Fraud")
      corporation.update!(tin_hash: "right-tin")

      post relink_admin_legal_entity_path(managed.hashid), params: { tax_legal_entity_id: corporation.hashid }

      replacement = corporation.linked_managed_legal_entities.sole
      expect(replacement.banned_reason).to be_nil
      expect(corporation).not_to be_tin_banned
    end

    it "refuses an entity that isn't the recipient's" do
      stranger = create(:user).personal_legal_entity

      post relink_admin_legal_entity_path(managed.hashid), params: { tax_legal_entity_id: stranger.hashid }

      expect(response).to redirect_to(legal_entity_path(managed))
      expect(flash[:error]).to include("recipient's active legal entities")
      expect(managed.reload).not_to be_archived
    end

    it "refuses an archived managed entity" do
      managed.archive!

      post relink_admin_legal_entity_path(managed.hashid), params: { tax_legal_entity_id: corporation.hashid }

      expect(flash[:error]).to include("Only an active managed legal entity")
      expect(corporation.linked_managed_legal_entities).to be_empty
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

    it "refuses another active managed entity paying the same recipient" do
      sibling = create(:legal_entity, :person, managing_event: event)
      create(:payee, event:, legal_entity: sibling, email: recipient.email)

      post move_payment_admin_legal_entity_path(managed.hashid), params: { payment_id: sent.hashid, destination_legal_entity_id: sibling.hashid }

      expect(flash[:error]).to be_present
      expect(sent.reload.legal_entity).to eq(managed)
    end

    it "shows the validation error instead of raising when the payment can't be saved" do
      allow_any_instance_of(Payment).to receive(:save!) do |payment|
        payment.errors.add(:base, "Payment is invalid")
        raise ActiveRecord::RecordInvalid, payment
      end

      post move_payment_admin_legal_entity_path(managed.hashid), params: { payment_id: sent.hashid, destination_legal_entity_id: replacement.hashid }

      expect(response).to redirect_to(legal_entity_path(managed))
      expect(flash[:error]).to eq("Payment is invalid")
      expect(sent.reload.legal_entity).to eq(managed)
    end

    it "refuses a destination paying someone else" do
      other = create(:legal_entity, :person, managing_event: event)
      create(:payee, event:, legal_entity: other, email: "someone@example.com")

      post move_payment_admin_legal_entity_path(managed.hashid), params: { payment_id: sent.hashid, destination_legal_entity_id: other.hashid }

      expect(flash[:error]).to be_present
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
