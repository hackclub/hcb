# frozen_string_literal: true

require "rails_helper"

RSpec.describe Payee, type: :model do
  describe "validations" do
    describe "email format" do
      it "is valid with a well-formed email" do
        expect(build(:payee, email: "orpheus@hackclub.com")).to be_valid
      end

      it "is invalid with a malformed email" do
        payee = build(:payee, email: "not an email")

        expect(payee).not_to be_valid
        expect(payee.errors[:email]).to include("is invalid")
      end

      it "does not block updates to existing payees whose email is unchanged" do
        payee = create(:payee)
        payee.update_column(:email, "legacy-bad-email")

        expect(payee.reload).to be_valid
      end
    end

    describe "name and email presence" do
      it "is invalid without a name or an email, even when neither was ever set" do
        payee = Payee.new(event: create(:event))

        expect(payee).not_to be_valid
        expect(payee.errors.full_messages).to contain_exactly("Name can't be blank", "Email can't be blank")
      end

      it "does not block updates to existing payees whose name is unchanged" do
        payee = create(:payee)
        payee.update_column(:display_name, "")

        expect(payee.reload).to be_valid
      end
    end

    describe "uniqueness of legal_entity_id scoped to event_id" do
      let_it_be(:event) { create(:event) }
      let_it_be(:legal_entity) { create(:legal_entity) }

      it "is valid when the legal entity is not yet linked to the event" do
        payee = build(:payee, event:, legal_entity:)
        expect(payee).to be_valid
      end

      it "is invalid when the same legal entity is linked to the same event twice" do
        create(:payee, event:, legal_entity:)
        duplicate = build(:payee, event:, legal_entity:)

        expect(duplicate).not_to be_valid
        expect(duplicate.errors[:legal_entity_id]).to include("has already been taken")
      end

      it "allows the same legal entity to be linked to different events" do
        other_event = create(:event)
        create(:payee, event:, legal_entity:)
        payee = build(:payee, event: other_event, legal_entity:)

        expect(payee).to be_valid
      end

      it "allows different legal entities to be linked to the same event" do
        other_legal_entity = create(:legal_entity)
        create(:payee, event:, legal_entity:)
        payee = build(:payee, event:, legal_entity: other_legal_entity)

        expect(payee).to be_valid
      end

      it "ignores archived payees" do
        create(:payee, event:, legal_entity:).archive!
        payee = create(:payee, event:, legal_entity:)

        expect(payee).to be_persisted
      end

      it "is invalid when unarchiving a payee whose legal entity is already linked to the event" do
        archived = create(:payee, event:, legal_entity:)
        archived.archive!
        create(:payee, event:, legal_entity:)

        archived.archived_at = nil
        expect(archived).not_to be_valid
        expect(archived.errors[:legal_entity_id]).to include("has already been taken")
      end
    end
  end

  describe "changing the email of a payee with an onboarding contract" do
    include ActiveJob::TestHelper

    let(:payee) { create(:payee, legal_entity: nil) }
    let(:position) { create(:payroll_position, payee:) }
    let_it_be(:organizer) { create(:user) }

    before do
      allow(User).to receive(:system_user).and_return(create(:user, email: User::SYSTEM_USER_EMAIL))
      allow_any_instance_of(Contract).to receive(:send_using_docuseal!)
      allow_any_instance_of(Contract).to receive(:archive_on_docuseal!)
      position.send_contract(organizer_user: organizer)
      position.update_columns(aasm_state: "onboarding")
    end

    it "reissues the contract, emails the organizer, and returns the position to review" do
      old_contract = position.contract

      perform_enqueued_jobs do
        payee.update!(email: "new@example.com")
      end

      delivered = ActionMailer::Base.deliveries.select { |m| m.subject.include?("issue in the agreement") }
      expect(delivered.map(&:to)).to eq([[organizer.email]])

      expect(old_contract.reload).to be_voided
      new_contract = position.reload.contract
      expect(new_contract.party(:contractor).email).to eq("new@example.com")
      expect(position).to be_under_review
      expect(payee.organizer_resign_position).to eq(position)

      mail = Contract::PartyMailer.with(party: new_contract.party(:organizer), message: +"hi").reissued
      expect(mail.to).to eq([organizer.email])
      expect(mail.body.encoded).to include("Sign a new agreement")
    end
  end

  describe "#assign_legal_entity!" do
    let_it_be(:event) { create(:event) }
    let_it_be(:legal_entity) { create(:legal_entity) }
    let_it_be(:payee) { create(:payee, event:, legal_entity: nil) }

    it "assigns the legal entity when no other payee on the event has it" do
      expect(payee.assign_legal_entity!(legal_entity)).to eq(payee)
      expect(payee.reload.legal_entity).to eq(legal_entity)
    end

    context "when another payee on the event already has the legal entity" do
      let_it_be(:existing) { create(:payee, event:, legal_entity:, email: payee.email) }

      it "moves payments and payroll positions to the existing payee and archives the duplicate" do
        payment = create(:payment, payee:)
        position = create(:payroll_position, payee:)

        expect(payee.assign_legal_entity!(legal_entity)).to eq(existing)

        expect(payment.reload.payee).to eq(existing)
        expect(position.reload.payee).to eq(existing)
        expect(payee.reload).to be_archived
        expect(payee.legal_entity).to be_nil
      end

      it "does not duplicate or delete any payments or payroll positions" do
        payments = create_list(:payment, 2, payee:) + [create(:payment, payee: existing)]
        positions = create_list(:payroll_position, 2, payee:) + [create(:payroll_position, payee: existing)]

        payment_count = Payment.count
        position_count = Payroll::Position.count

        payee.assign_legal_entity!(legal_entity)

        expect(Payment.count).to eq(payment_count)
        expect(Payroll::Position.count).to eq(position_count)

        expect(existing.payments.reload).to match_array(payments)
        expect(existing.payroll_positions.reload).to match_array(positions)
        expect(payee.payments.reload).to be_empty
        expect(payee.payroll_positions.reload).to be_empty
      end
    end

    context "when the legal entity is a corporation" do
      let_it_be(:corporation) { create(:legal_entity, entity_type: :corporation) }

      it "stops requiring a tax form for pending payments that don't need one from a corporation" do
        services = create(:payment, payee:, classification: :general_services)
        legal = create(:payment, payee:, classification: :attorney_or_medical_services)
        expect(services.requires_tax_form).to be true

        payee.assign_legal_entity!(corporation)

        expect(services.reload.requires_tax_form).to be false
        expect(legal.reload.requires_tax_form).to be true
        expect(corporation.pending_payable_requirements(requires_tax_form: services.requires_tax_form)).to be_empty
      end

      it "recalculates when the legal entity is set without assign_legal_entity!" do
        payment = create(:payment, payee:, classification: :general_services)

        payee.update!(legal_entity: corporation)

        expect(payment.reload.requires_tax_form).to be false
      end

      it "recalculates payments moved to an existing payee" do
        existing = create(:payee, event:, legal_entity: corporation, email: payee.email)
        payment = create(:payment, payee:, classification: :general_services)

        expect(payee.assign_legal_entity!(corporation)).to eq(existing)

        expect(payment.reload.payee).to eq(existing)
        expect(payment.requires_tax_form).to be false
      end

      it "sends the payment right away if the corporation has a payout method" do
        allow_any_instance_of(Payment::Attempt).to receive(:create_transfer!)
        create(:legal_entity_payout_method, legal_entity: corporation, default: true)
        payment = create(:payment, payee:, classification: :general_services)

        expect { payee.assign_legal_entity!(corporation) }.to change { payment.attempts.count }.from(0).to(1)
      end
    end

    it "still requires a tax form when the legal entity isn't a corporation" do
      payment = create(:payment, payee:, classification: :general_services)

      payee.assign_legal_entity!(legal_entity)

      expect(payment.reload.requires_tax_form).to be true
    end

    it "does not merge into a payee with a different email" do
      create(:payee, event:, legal_entity:, email: "other@example.com")

      expect { payee.assign_legal_entity!(legal_entity) }.to raise_error(ActiveRecord::RecordInvalid, /has already been taken/)
      expect(payee.reload).not_to be_archived
    end

    it "ignores archived payees with the legal entity" do
      create(:payee, event:, legal_entity:).archive!

      expect(payee.assign_legal_entity!(legal_entity)).to eq(payee)
      expect(payee.reload.legal_entity).to eq(legal_entity)
    end
  end
end
