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
    let(:entity) { create(:legal_entity, :person) }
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

  describe "entity type changes" do
    let(:event) { create(:event) }
    let(:managed) { create(:legal_entity, :person, managing_event: event) }
    let!(:payee) { create(:payee, event:, legal_entity: managed) }

    before { allow(PaymentMailer).to receive(:with).and_return(double.as_null_object) }

    it "refuses to change the type once a payment has gone out under it" do
      create(:payment, payee:).update_columns(aasm_state: "sent", sent_at: Time.current)

      managed.entity_type = :corporation

      expect(managed).not_to be_valid
      expect(managed.errors[:entity_type]).to include("can't change once payments have gone out under it")
    end

    it "allows changing the type while every payment is still pending" do
      create(:payment, payee:)

      managed.entity_type = :corporation

      expect(managed).to be_valid
    end
  end

  describe "linking a managed legal entity to a tax legal entity" do
    let(:user) { create(:user) }
    let(:target) { user.personal_legal_entity }
    let(:event) { create(:event) }
    let(:managed) { create(:legal_entity, :business, managing_event: event, name: "Orpheus") }
    let!(:payee) { create(:payee, event:, legal_entity: managed, email: user.email) }

    it "takes the linked entity's type and TIN" do
      target.update!(tin_hash: "abc")

      managed.link_tax_legal_entity!(target)

      expect(managed.reload.tax_legal_entity).to eq(target)
      expect(managed.entity_type).to eq("person")
      expect(managed.tin_hash).to eq("abc")
      expect(managed.tax_entity).to eq(target)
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

    it "can't link to an entity archived since it was loaded" do
      stale = LegalEntity.find(target.id)
      LegalEntity.find(target.id).archive!

      expect { managed.link_tax_legal_entity!(stale) }.to raise_error(ActiveRecord::RecordInvalid, /can't be archived/)
      expect(managed.reload.tax_legal_entity).to be_nil
    end

    it "can't link once its payee's email has changed to someone else's since it was loaded" do
      stale = LegalEntity.find(managed.id)
      stale.payees.load
      payee.update!(email: create(:user).email)

      expect { stale.link_tax_legal_entity!(target) }.to raise_error(ActiveRecord::RecordInvalid, /must belong to the recipient/)
      expect(managed.reload.tax_legal_entity).to be_nil
    end

    it "isn't payable once the entity it's linked to is archived" do
      managed.link_tax_legal_entity!(target)
      # Without archive!'s cascade, as when the two race.
      target.update_columns(archived_at: Time.current)

      expect(managed.reload.pending_payable_requirements(requires_tax_form: false)).to include(:not_archived)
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

    describe "#can_link_tax_legal_entity?" do
      it "is true for an unlinked managed entity, even one with its own completed form" do
        create(:tax_form, :completed, :manual, legal_entity: managed, source: :manual)

        expect(managed.can_link_tax_legal_entity?).to be(true)
      end

      it "is false for an unmanaged entity and once archived" do
        expect(target.can_link_tax_legal_entity?).to be(false)

        managed.archive!
        expect(managed.can_link_tax_legal_entity?).to be(false)
      end

      it "is false once linked" do
        managed.link_tax_legal_entity!(target)

        expect(managed.reload.can_link_tax_legal_entity?).to be(false)
      end
    end

    describe "#hand_over_electronic_consent!" do
      it "carries the recipient's answer on the managed entity over to the entity it's linking to" do
        answered_at = 2.days.ago.change(usec: 0)
        managed.update!(electronic_consent: false, electronic_consent_at: answered_at)

        managed.hand_over_electronic_consent!(target)
        managed.link_tax_legal_entity!(target)

        expect(target.reload).to have_attributes(electronic_consent: false, electronic_consent_at: answered_at)
        expect(managed.reload.electronic_consent).to be(false)
      end

      it "leaves an answer the recipient already gave on the entity it's linking to" do
        managed.update!(electronic_consent: false, electronic_consent_at: 2.days.ago)
        target.update!(electronic_consent: true, electronic_consent_at: 1.day.ago)

        managed.hand_over_electronic_consent!(target)

        expect(target.reload.electronic_consent).to be(true)
      end
    end

    it "can't change once set" do
      managed.link_tax_legal_entity!(target)
      managed.tax_legal_entity = create(:user).personal_legal_entity
      expect(managed).not_to be_valid
      expect(managed.errors[:tax_legal_entity]).to include("cannot change once set")
    end

    it "is enforced by the database to be managed" do
      other = create(:legal_entity, :person)

      expect { other.update_column(:tax_legal_entity_id, target.id) }.to raise_error(ActiveRecord::StatementInvalid, /legal_entities_tax_legal_entity_only_when_managed/)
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

    it "keeps a discarded form from completing once linked" do
      form = build(:tax_form, :sent, legal_entity: managed)
      form.save!(validate: false)
      managed.link_tax_legal_entity!(target)

      form.reload.update!(taxbandits_status: :completed)

      expect(form.reload).to be_discarded
      expect(managed.reload.tin_hash).to be_nil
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

    it "is archived along with the linked entity" do
      managed.link_tax_legal_entity!(target)

      target.archive!

      expect(managed.reload).to be_archived
    end

    it "freezes the payee's email" do
      expect(payee.email_frozen?).to be(false)

      managed.link_tax_legal_entity!(target)

      expect(payee.reload.email_frozen?).to be(true)
    end

    describe "#managed_payee" do
      # Payee allows a managed entity only one now; older ones may have more.
      def legacy_payee(**attributes)
        build(:payee, event:, legal_entity: managed, **attributes).tap { |extra| extra.save!(validate: false) }
      end

      it "is its active payee, even when an archived one is newer" do
        payee.update!(email: "first@example.com")
        legacy_payee(email: "newer@example.com", archived_at: Time.current)

        expect(managed.managed_payee).to eq(payee)
        expect(managed.recipient_email).to eq("first@example.com")
      end

      it "is the payee archived last once none is active" do
        payee.update_columns(archived_at: 2.days.ago)
        archived_last = legacy_payee(email: user.email, archived_at: 1.day.ago)
        legacy_payee(email: "older@example.com", archived_at: 3.days.ago)

        expect(managed.managed_payee).to eq(archived_last)
      end

      it "is nil for an unmanaged entity" do
        create(:payee, legal_entity: target)

        expect(target.managed_payee).to be_nil
        expect(target.recipient_email).to be_nil
        expect(target.recipient).to be_nil
      end
    end

    describe "#recipient_legal_entities" do
      it "is the recipient's active, unmanaged entities" do
        business = create(:legal_entity, :business, name: "Acme", users: [user])
        create(:legal_entity, :business, name: "Old", users: [user], archived_at: Time.current)
        create(:user).personal_legal_entity

        expect(managed.recipient_legal_entities).to contain_exactly(target, business)
      end

      it "is empty when the recipient has no account" do
        payee.update!(email: "nobody@example.com")

        expect(managed.recipient_legal_entities).to be_empty
      end
    end

    describe "#sibling_managed_legal_entities" do
      it "is the event's other active managed entities paying the same recipient" do
        sibling = create(:legal_entity, :business, managing_event: event)
        create(:payee, event:, legal_entity: sibling, email: user.email)
        other_recipient = create(:legal_entity, :business, managing_event: event)
        create(:payee, event:, legal_entity: other_recipient, email: "someone@example.com")
        archived = create(:legal_entity, :business, managing_event: event, archived_at: Time.current)
        create(:payee, event:, legal_entity: archived, email: user.email)

        expect(managed.sibling_managed_legal_entities).to contain_exactly(sibling)
      end
    end

    describe "#effective_banned_reason" do
      it "is its own reason, or that of an entity sharing its TIN" do
        other = create(:legal_entity, :person, tin_hash: "abc", banned_reason: "Fraud")
        managed.update!(tin_hash: "abc")

        expect(managed.effective_banned_reason).to eq("Fraud")

        managed.update_columns(banned_reason: "Chargebacks")
        expect(managed.effective_banned_reason).to eq("Chargebacks")
        expect(other.effective_banned_reason).to eq("Fraud")
      end

      it "is nil when nothing is banned" do
        expect(managed.effective_banned_reason).to be_nil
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
end
