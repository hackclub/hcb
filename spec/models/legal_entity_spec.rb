# frozen_string_literal: true

require "rails_helper"

RSpec.describe LegalEntity, type: :model do
  let(:legal_entity) { create(:legal_entity) }

  def build_ach
    LegalEntity::PayoutMethod::AchTransfer.create!(account_number: "12345678", routing_number: "021000021")
  end

  def build_check
    LegalEntity::PayoutMethod::Check.create!(
      address_line1: "1 Main St",
      address_city: "New York",
      address_state: "NY",
      address_postal_code: "10001"
    )
  end

  describe "#ledger" do
    it "creates a primary ledger when the legal entity is created" do
      expect(legal_entity.ledger).to be_persisted
      expect(legal_entity.ledger).to be_primary
      expect(legal_entity.ledger.legal_entity).to eq(legal_entity)
    end
  end

  describe "#payout_methods" do
    it "returns the entity's payout methods" do
      ach = legal_entity.payout_methods.create!(details: build_ach)
      check = legal_entity.payout_methods.create!(details: build_check)

      expect(legal_entity.payout_methods).to contain_exactly(ach, check)
    end
  end

  describe "#default_payout_method" do
    it "returns the payout method flagged as default" do
      legal_entity.payout_methods.create!(details: build_ach)
      default = legal_entity.payout_methods.create!(details: build_check, default: true)

      expect(legal_entity.default_payout_method).to eq(default)
    end

    it "returns nil when no default is set" do
      legal_entity.payout_methods.create!(details: build_ach)
      expect(legal_entity.default_payout_method).to be_nil
    end
  end

  describe "#mismatched_tax_form" do
    let(:legal_entity) { create(:legal_entity, tin_hash: "abc") }

    it "returns a completed form whose TIN differs from the entity's" do
      other = create(:tax_form, :completed, legal_entity:, tin_hash: "def")

      expect(legal_entity.mismatched_tax_form).to eq(other)
    end

    it "ignores a form carrying the entity's own TIN" do
      create(:tax_form, :completed, legal_entity:, tin_hash: "abc")

      expect(legal_entity.mismatched_tax_form).to be_nil
    end

    it "ignores a form that has no TIN yet" do
      create(:tax_form, :sent, legal_entity:, tin_hash: nil)

      expect(legal_entity.mismatched_tax_form).to be_nil
    end

    it "ignores a completed form that never produced a TIN" do
      create(:tax_form, :completed, legal_entity:, tin_hash: nil)

      expect(legal_entity.mismatched_tax_form).to be_nil
    end

    it "ignores a discarded form" do
      create(:tax_form, :completed, legal_entity:, tin_hash: "def", aasm_state: :discarded)

      expect(legal_entity.mismatched_tax_form).to be_nil
    end

    it "returns nil when the entity has no TIN of its own to compare against" do
      entity = create(:legal_entity, tin_hash: nil)
      create(:tax_form, :completed, legal_entity: entity, tin_hash: "def")

      expect(entity.mismatched_tax_form).to be_nil
    end
  end

  describe "#payable?" do
    it "stays payable while a newly started tax form is still pending" do
      entity = create(:legal_entity, tin_hash: "abc")
      create(:tax_form, :completed, legal_entity: entity, tin_hash: "abc",
                                    taxbandits_tin_matching_status: :success)
      create(:tax_form, :sent, legal_entity: entity, tin_hash: nil)

      expect(entity.reload).to be_payable
    end

    it "is not payable once a completed form reports a different TIN" do
      entity = create(:legal_entity, tin_hash: "abc")
      create(:tax_form, :completed, legal_entity: entity, tin_hash: "abc",
                                    taxbandits_tin_matching_status: :success)
      create(:tax_form, :completed, legal_entity: entity, tin_hash: "def")

      expect(entity.reload).not_to be_payable
    end

    it "is not payable once archived" do
      entity = create(:legal_entity, tin_hash: "abc", archived_at: Time.current)
      create(:tax_form, :completed, legal_entity: entity, tin_hash: "abc",
                                    taxbandits_tin_matching_status: :success)

      expect(entity.reload).not_to be_payable
    end

    it "is not payable when the only completed form is for a different entity type" do
      entity = create(:legal_entity, :person, tin_hash: "abc")
      create(:tax_form, :completed, legal_entity: entity, tin_hash: "abc",
                                    entity_type: :business,
                                    taxbandits_tin_matching_status: :success)

      expect(entity.reload).not_to be_payable
    end

    context "when requires_tax_form: false" do
      it "is payable without any tax form at all" do
        entity = create(:legal_entity)

        expect(entity.payable?(requires_tax_form: false)).to be true
      end

      it "is still not payable when tin banned" do
        entity = create(:legal_entity)
        allow(entity).to receive(:tin_banned?).and_return(true)

        expect(entity.payable?(requires_tax_form: false)).to be false
      end

      it "is still not payable when archived" do
        entity = create(:legal_entity, archived_at: Time.current)

        expect(entity.payable?(requires_tax_form: false)).to be false
      end
    end
  end

  describe "#tax_form_required?" do
    let_it_be(:entity) { create(:legal_entity, :person) }
    let(:payee) { create(:payee, legal_entity: entity) }

    # A fresh legal entity has no default payout method, so a payment that
    # doesn't need a tax form still stops at "missing_payout_method" rather
    # than advancing past pending_legal_entity — exactly the state we want to
    # assert against here.
    before { allow(PaymentMailer).to receive(:with).and_return(double.as_null_object) }

    it "is false with no pending payments" do
      expect(entity.tax_form_required?).to be false
    end

    it "is false when the only pending payment isn't tax reportable" do
      create(:payment, payee:, amount_cents: 100_000, classification: :goods)

      expect(entity.reload.tax_form_required?).to be false
    end

    it "is true when a pending payment requires a tax form" do
      create(:payment, payee:, amount_cents: 100_000, classification: :general_services)

      expect(entity.reload.tax_form_required?).to be true
    end

    it "is true when a payroll position is onboarding" do
      create(:payroll_position, payee:, aasm_state: "onboarding")

      expect(entity.tax_form_required?).to be true
      expect(entity.tax_form_required_by_own_payments?).to be true
    end

    context "with linked managed entities" do
      let_it_be(:event) { create(:event) }
      let_it_be(:managed) { create(:legal_entity, :person, managing_event: event) }
      let(:managed_payee) { create(:payee, event:, legal_entity: managed) }

      before { managed.link_tax_legal_entity!(entity) }

      it "counts their payments, but not as its own" do
        create(:payment, payee: managed_payee, amount_cents: 100_000, classification: :general_services)

        expect(entity.tax_form_required?).to be true
        expect(entity.tax_form_required_by_own_payments?).to be false
      end

      it "ignores archived ones" do
        create(:payment, payee: managed_payee, amount_cents: 100_000, classification: :general_services)
        managed.update_columns(archived_at: Time.current)

        expect(entity.tax_form_required?).to be false
      end
    end
  end

  describe "#entity_type_mismatched_tax_form" do
    it "returns a completed form whose entity type differs from the entity's" do
      entity = create(:legal_entity, :person)
      other = create(:tax_form, :completed, legal_entity: entity, entity_type: :business)

      expect(entity.entity_type_mismatched_tax_form).to eq(other)
    end

    it "ignores a form of the same entity type" do
      entity = create(:legal_entity, :person)
      create(:tax_form, :completed, legal_entity: entity, entity_type: :person)

      expect(entity.entity_type_mismatched_tax_form).to be_nil
    end

    it "ignores a form that predates entity-type import" do
      entity = create(:legal_entity, :person)
      create(:tax_form, :completed, legal_entity: entity, entity_type: nil)

      expect(entity.entity_type_mismatched_tax_form).to be_nil
    end

    it "ignores a discarded form" do
      entity = create(:legal_entity, :person)
      create(:tax_form, :completed, legal_entity: entity, entity_type: :business,
                                    aasm_state: :discarded)

      expect(entity.entity_type_mismatched_tax_form).to be_nil
    end
  end

  describe "#completed_tax_form?" do
    it "stays true after a new tax form is started" do
      entity = create(:legal_entity, tin_hash: "abc")
      create(:tax_form, :completed, legal_entity: entity, tin_hash: "abc")
      # A pending form outranks the completed one in latest_tax_form (NULLS FIRST).
      create(:tax_form, :sent, legal_entity: entity, tin_hash: nil)

      expect(entity.completed_tax_form?).to be true
    end

    it "is false when no form has completed" do
      entity = create(:legal_entity)
      create(:tax_form, :sent, legal_entity: entity)

      expect(entity.completed_tax_form?).to be false
    end
  end

  describe "TIN immutability" do
    it "refuses to change a TIN once it is set" do
      entity = create(:legal_entity, tin_hash: "abc")

      entity.tin_hash = "def"

      expect(entity).not_to be_valid
      expect(entity.errors[:tin_hash]).to include("cannot change once set")
    end
  end

  describe "linking a managed legal entity to a tax legal entity" do
    let_it_be(:user) { create(:user) }
    let(:target) { user.personal_legal_entity }
    let_it_be(:event) { create(:event) }
    let_it_be(:managed) { create(:legal_entity, :business, managing_event: event, name: "Orpheus") }
    let!(:payee) { create(:payee, event:, legal_entity: managed, email: user.email) }

    it "takes the linked entity's type and TIN" do
      target.update!(tin_hash: "abc")

      managed.link_tax_legal_entity!(target)

      expect(managed.reload.tax_legal_entity).to eq(target)
      expect(managed.entity_type).to eq("person")
      expect(managed.tin_hash).to eq("abc")
      expect(managed.tax_entity).to eq(target)
    end

    # Each payment locks its organization, so any other order could deadlock with
    # another recipient's payments.
    it "sends the pending payments of both in organization order" do
      allow(ColumnService).to receive(:get).and_return("full_name" => "Chase")
      organizations = [event, *create_list(:event, 2)]
      organizations.each { |organization| create(:canonical_event_mapping, event: organization, canonical_transaction: create(:canonical_transaction, amount_cents: 500_00)) }
      managed.link_tax_legal_entity!(target)
      [managed, target].each { |legal_entity| legal_entity.payout_methods.create!(details: build_ach, default: true) }

      payees = organizations.drop(1).map { |organization| create(:payee, event: organization, legal_entity: target) }
      [*payees.reverse, payee].each { |recipient| create(:payment, payee: recipient) }
      create(:tax_form, :completed, legal_entity: target)

      expect { target.reload.refresh_pending_contractors_payments! }.to change(AchTransfer, :count).by(3)
      expect(AchTransfer.last(3).map(&:event_id)).to eq(organizations.map(&:id))
    end

    it "can't be linked from an unmanaged entity" do
      other = create(:legal_entity, :person)

      other.tax_legal_entity = target
      expect(other).not_to be_valid
      expect(other.errors[:tax_legal_entity]).to include("can only be linked from a managed legal entity")
    end

    it "can't link to a managed entity" do
      other_managed = create(:legal_entity, :business, managing_event: event)

      expect { managed.link_tax_legal_entity!(other_managed) }.to raise_error(ActiveRecord::RecordInvalid, /can't be a managed legal entity/)
    end

    it "can't link to an archived entity" do
      business = create(:legal_entity, :business, name: "Acme", users: [user], archived_at: Time.current)

      expect { managed.link_tax_legal_entity!(business) }.to raise_error(ActiveRecord::RecordInvalid, /can't be archived/)
    end

    it "can't link to an entity the recipient doesn't belong to" do
      stranger = create(:user).personal_legal_entity

      expect { managed.link_tax_legal_entity!(stranger) }.to raise_error(ActiveRecord::RecordInvalid, /must belong to the recipient/)
    end

    it "can't link to an entity with a different TIN" do
      managed.update!(tin_hash: "abc")
      target.update!(tin_hash: "def")

      expect { managed.link_tax_legal_entity!(target) }.to raise_error(ActiveRecord::RecordInvalid, /different TIN/)
    end

    it "links over a completed form of its own, whose tax information the linked entity's then supersedes" do
      own_form = create(:tax_form, :completed, :manual, legal_entity: managed, source: :manual)
      target_form = create(:tax_form, :completed, legal_entity: target)

      managed.link_tax_legal_entity!(target)

      expect(managed.reload.tax_legal_entity).to eq(target)
      expect(managed.latest_completed_tax_form).to eq(target_form)
      expect(own_form.reload).to have_attributes(legal_entity: managed, aasm_state: "completed")
    end

    describe "electronic consent" do
      it "carries the recipient's answer on the managed entity over to the entity it's linking to" do
        answered_at = 2.days.ago.change(usec: 0)
        managed.update!(electronic_consent: false, electronic_consent_at: answered_at)

        managed.hand_over_electronic_consent!(target)
        managed.link_tax_legal_entity!(target)

        expect(target.reload).to have_attributes(electronic_consent: false, electronic_consent_at: answered_at)
        expect(managed.reload.electronic_consent).to be(false)
      end

      it "is recorded on the linked entity once linked" do
        managed.link_tax_legal_entity!(target)

        managed.record_electronic_consent!(true)

        expect(target.reload.electronic_consent).to be(true)
        expect(managed.reload.electronic_consent).to be_nil
      end

      it "is read from the linked entity once linked" do
        answered_at = 1.day.ago.change(usec: 0)
        managed.link_tax_legal_entity!(target)
        target.update!(electronic_consent: true, electronic_consent_at: answered_at)

        expect(managed.effective_electronic_consent).to be(true)
        expect(managed.effective_electronic_consent_at).to eq(answered_at)
      end
    end

    it "can't change once set" do
      managed.link_tax_legal_entity!(target)
      managed.tax_legal_entity = create(:user).personal_legal_entity
      expect(managed).not_to be_valid
      expect(managed.errors[:tax_legal_entity]).to include("cannot change once set")
    end

    it "keeps the linked entity's type from changing out from under it" do
      managed.link_tax_legal_entity!(target)

      target.entity_type = :business
      expect(target).not_to be_valid
      expect(target.errors[:entity_type]).to include("must match the managed legal entities linked to this one")
    end

    it "uses the linked entity's tax forms for payability" do
      managed.link_tax_legal_entity!(target)
      create(:payment, payee:)

      expect(managed.reload.pending_payable_requirements).to include(:form_present)

      create(:tax_form, :completed, legal_entity: target, tin_hash: "abc", tin_verified: true)
      managed.reload

      expect(managed.latest_completed_tax_form).to be_present
      expect(managed.pending_payable_requirements).to be_empty
    end

    it "discards forms started on it before linking" do
      sent = build(:tax_form, :sent, legal_entity: managed)
      sent.save!(validate: false)
      pending = build(:tax_form, legal_entity: managed)
      pending.save!(validate: false)

      managed.link_tax_legal_entity!(target)

      expect(sent.reload).to be_discarded
      expect(pending.reload).to be_discarded
      expect(managed.reload.latest_completed_tax_form).to be_nil
      expect(managed.latest_tax_form).to be_nil
    end

    it "picks up the linked entity's TIN once it has one" do
      managed.link_tax_legal_entity!(target)
      expect(managed.reload.tin_hash).to be_nil

      target.update!(tin_hash: "abc")

      expect(managed.reload.tin_hash).to eq("abc")
    end

    it "makes the linked entity's tax form required while the managed entity is waiting on it" do
      managed.link_tax_legal_entity!(target)
      expect(target.tax_form_required?).to be(false)

      create(:payment, payee:)

      expect(target.tax_form_required?).to be(true)
    end

    it "counts the managed entity's payments toward the linked entity's TIN before it has one" do
      managed.link_tax_legal_entity!(target)
      payment = create(:payment, payee:)

      expect(target.tax_identification_number.payments).to include(payment)
    end

    it "freezes the payee's email" do
      expect(payee.email_frozen?).to be(false)

      managed.link_tax_legal_entity!(target)

      expect(payee.reload.email_frozen?).to be(true)
    end

    describe "#managed_recipient_legal_entities" do
      it "is the recipient's active, unmanaged entities" do
        business = create(:legal_entity, :business, name: "Acme", users: [user])
        create(:legal_entity, :business, name: "Old", users: [user], archived_at: Time.current)
        create(:user).personal_legal_entity

        expect(managed.managed_recipient_legal_entities).to contain_exactly(target, business)
      end
    end

    describe "#current_replacement" do
      it "follows replacements to the active entity" do
        middle = create(:legal_entity, :person, managing_event: event, archived_at: Time.current)
        latest = create(:legal_entity, :person, managing_event: event)
        middle.update!(replaced_by: latest)
        managed.update!(archived_at: Time.current, replaced_by: middle)

        expect(managed.current_replacement).to eq(latest)
      end

      it "is nil when the entity was never replaced" do
        expect(managed.current_replacement).to be_nil
      end
    end

    describe "#needs_tax_legal_entity?" do
      it "is true for an unlinked managed entity with a payment waiting on a tax form" do
        create(:payment, payee:)

        expect(managed.needs_tax_legal_entity?).to be(true)
      end

      it "is false when nothing needs a tax form" do
        expect(managed.needs_tax_legal_entity?).to be(false)
      end

      it "is false once linked" do
        create(:payment, payee:)
        managed.link_tax_legal_entity!(target)

        expect(managed.reload.needs_tax_legal_entity?).to be(false)
      end

      it "is false when the organization entered a completed form for it" do
        create(:payment, payee:)
        create(:tax_form, :completed, :manual, legal_entity: managed, source: :manual)

        expect(managed.needs_tax_legal_entity?).to be(false)
      end
    end
  end

  describe "#tin_banned?" do
    let(:event) { create(:event) }

    def expect_tin_banned(banned:, clean:)
      banned.each { |le| expect(le).to be_tin_banned, "#{le.name} should be banned" }
      clean.each { |le| expect(le).not_to be_tin_banned, "#{le.name} shouldn't be banned" }
    end

    it "covers every way an entity can be banned, linked or not" do
      clean = create(:legal_entity, name: "clean")
      own = create(:legal_entity, name: "own", banned_reason: "fraud")
      shares_tin = create(:legal_entity, name: "shares TIN", tin_hash: "banned-tin")
      create(:legal_entity, tin_hash: "banned-tin", banned_reason: "fraud")
      other_tin = create(:legal_entity, name: "other TIN", tin_hash: "clean-tin", banned_reason: "")
      blank_reason = create(:legal_entity, name: "blank reason", banned_reason: "   ")

      via_linked = create(:legal_entity, :person, name: "via linked")
      create(:legal_entity, :person, managing_event: event, tax_legal_entity: via_linked, banned_reason: "fraud")

      via_replaced = create(:legal_entity, :person, name: "via replaced")
      replacement = create(:legal_entity, :person, managing_event: event, tax_legal_entity: via_replaced)
      create(:legal_entity, :person, managing_event: event, replaced_by: replacement, banned_reason: "fraud", archived_at: Time.current)

      banned_person = create(:legal_entity, :person, name: "banned person", banned_reason: "fraud")
      linked_to_banned = create(:legal_entity, :person, name: "linked to banned", managing_event: event, tax_legal_entity: banned_person)
      linked_to_clean = create(:legal_entity, :person, name: "linked to clean", managing_event: event, tax_legal_entity: create(:legal_entity, :person, name: "clean person"))

      expect_tin_banned(banned: [own, shares_tin, via_linked, via_replaced, linked_to_banned],
                        clean: [clean, other_tin, blank_reason, linked_to_clean])
    end
  end
end
