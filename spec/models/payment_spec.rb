# frozen_string_literal: true

require "rails_helper"

RSpec.describe Payment, type: :model do
  let(:payee) { create(:payee) }
  subject(:payment) { build(:payment, payee:) }

  before do
    # Suppress all PaymentMailer deliveries by default so that after_create
    # callbacks don't interfere with unrelated tests. Tests that assert mailer
    # behaviour override this stub in the test body.
    allow(PaymentMailer).to receive(:with).and_return(double.as_null_object)
    stub_legal_entity(payment, payable: false, payout_method: nil)
  end

  def stub_legal_entity(payment, payable:, payout_method:)
    legal_entity = double("LegalEntity", payable?: payable, default_payout_method: payout_method, default_payout_method_ready?: payout_method&.ready_for_payout? || false).as_null_object
    # Stub directly on payment so the stub survives with_lock's reload (which
    # resets association caches). has_one :through issues SQL, not a Ruby
    # delegation, so stubbing payee.legal_entity won't intercept it.
    allow(payment).to receive(:legal_entity).and_return(legal_entity)
  end

  it "can't be created for a frozen org" do
    payee.event.update!(financially_frozen: true)

    expect(payment).not_to be_valid
    expect(payment.errors[:base].join).to include("frozen")
  end

  describe "state machine" do
    describe "initial state" do
      it "starts as pending_legal_entity" do
        expect(payment).to be_pending_legal_entity
      end
    end

    describe "#mark_sent!" do
      before do
        payment.save!
        payment.update_columns(aasm_state: "under_review")
      end

      it "delivers the sent mailer" do
        mail = double("mail", deliver_later: true)
        allow(PaymentMailer).to receive_message_chain(:with, :sent).and_return(mail)
        payment.mark_sent!
        expect(mail).to have_received(:deliver_later)
      end

      it "skips the sent mailer when notify is false" do
        mail = double("mail", deliver_later: true)
        allow(PaymentMailer).to receive_message_chain(:with, :sent).and_return(mail)
        payment.mark_sent!(notify: false)
        expect(payment).to be_sent
        expect(mail).not_to have_received(:deliver_later)
      end
    end

    describe "#mark_rejected!" do
      before do
        payment.save!
        payment.update_columns(aasm_state: "under_review")
      end
    end

  end

  describe "after_create" do
    let(:payee) { create(:payee) }

    def create_payment_with_legal_entity(payable:, payout_method:)
      payment = build(:payment, payee:)
      stub_legal_entity(payment, payable:, payout_method:)
      payment.save!
      payment
    end

    context "when the legal entity is payable and has a default payout method" do
      let_it_be(:payout_method) { create(:legal_entity_payout_method) }

      before do
        allow_any_instance_of(Payment::Attempt).to receive(:create_transfer!)
        allow_any_instance_of(Payment::Attempt).to receive(:legal_entity_payable)
      end

      it "creates a Payment::Attempt with that payout method" do
        payment = create_payment_with_legal_entity(payable: true, payout_method:)
        expect(payment.attempts.count).to eq 1
        expect(payment.attempts.first.payout_method).to eq payout_method
      end

      it "does not send any mailer" do
        expect(PaymentMailer).not_to receive(:with)
        create_payment_with_legal_entity(payable: true, payout_method:)
      end
    end

    context "when the legal entity is payable but its default payout method is incomplete" do
      let_it_be(:payout_method) { create(:legal_entity_payout_method) }

      before { allow(payout_method).to receive(:incomplete?).and_return(true) }

      it "holds the payment without creating an attempt" do
        payment = create_payment_with_legal_entity(payable: true, payout_method:)
        expect(payment.attempts).to be_empty
        expect(payment).to be_pending_legal_entity
      end
    end

    context "when the legal entity is payable but has no default payout method" do
      it "does not create any attempt" do
        payment = create_payment_with_legal_entity(payable: true, payout_method: nil)
        expect(payment.attempts).to be_empty
      end

      it "delivers the missing_payout_method mailer" do
        mail = double("mail", deliver_later: true)
        allow(PaymentMailer).to receive_message_chain(:with, :missing_payout_method).and_return(mail)
        create_payment_with_legal_entity(payable: true, payout_method: nil)
        expect(mail).to have_received(:deliver_later)
      end
    end

    context "when the legal entity is not payable" do
      it "does not create any attempt" do
        payment = create_payment_with_legal_entity(payable: false, payout_method: nil)
        expect(payment.attempts).to be_empty
      end

      it "delivers the missing_tax_information mailer" do
        mail = double("mail", deliver_later: true)
        allow(PaymentMailer).to receive_message_chain(:with, :missing_tax_information).and_return(mail)
        create_payment_with_legal_entity(payable: false, payout_method: nil)
        expect(mail).to have_received(:deliver_later)
      end
    end

    context "when the legal entity lacks a completed tax form but the payment doesn't require one" do
      let_it_be(:payout_method) { create(:legal_entity_payout_method) }

      # Mirrors LegalEntity#payable?: payable only once the tax form requirement
      # is dropped, so these examples fail if Payment stops passing
      # requires_tax_form through to legal_entity.payable?.
      def stub_conditionally_payable_legal_entity(payment, payout_method:)
        legal_entity = double("LegalEntity", default_payout_method: payout_method).as_null_object
        allow(legal_entity).to receive(:payable?) { |requires_tax_form: true| !requires_tax_form }
        allow(payment).to receive(:legal_entity).and_return(legal_entity)
      end

      before do
        allow_any_instance_of(Payment::Attempt).to receive(:create_transfer!)
        allow_any_instance_of(Payment::Attempt).to receive(:legal_entity_payable)
      end

      it "creates an attempt when the payment is not tax reportable" do
        payment = build(:payment, payee:, classification: :goods)
        stub_conditionally_payable_legal_entity(payment, payout_method:)
        payment.save!

        expect(payment.attempts.count).to eq 1
      end

      it "does not create an attempt when the payment requires a tax form" do
        payment = build(:payment, payee:, amount_cents: 100_000, classification: :general_services)
        stub_conditionally_payable_legal_entity(payment, payout_method:)
        payment.save!

        expect(payment.attempts).to be_empty
      end
    end
  end

  describe "initial email" do
    before { allow(PaymentMailer).to receive(:with).and_call_original }

    let(:legal_entity) { create(:legal_entity, :person) }

    context "when the payment doesn't require a tax form" do
      it "asks a recipient without a legal entity to choose one" do
        payee = create(:payee, legal_entity: nil)

        expect { create(:payment, payee:, classification: :goods) }
          .to have_enqueued_mail(PaymentMailer, :missing_legal_entity).once
          .and(have_enqueued_mail(PaymentMailer).once)
      end

      it "asks a recipient without a tax form for a payout method" do
        payee = create(:payee, legal_entity:)

        expect { create(:payment, payee:, classification: :goods) }
          .to have_enqueued_mail(PaymentMailer, :missing_payout_method).once
          .and(have_enqueued_mail(PaymentMailer).once)
      end

      it "doesn't ask a banned recipient for anything" do
        legal_entity.update!(banned_reason: "confirmed fraud")
        payee = create(:payee, legal_entity:)

        expect { create(:payment, payee:, classification: :goods) }
          .not_to have_enqueued_mail(PaymentMailer)
      end
    end

    context "when the payment requires a tax form" do
      it "asks a recipient without a legal entity for tax information" do
        payee = create(:payee, legal_entity: nil)

        expect { create(:payment, payee:, classification: :general_services) }
          .to have_enqueued_mail(PaymentMailer, :missing_tax_information).once
      end

      it "asks a recipient without a tax form for tax information" do
        payee = create(:payee, legal_entity:)

        expect { create(:payment, payee:, classification: :general_services) }
          .to have_enqueued_mail(PaymentMailer, :missing_tax_information).once
      end
    end
  end

  describe "#requires_tax_form" do
    it "is true for a tax reportable payment, regardless of amount" do
      payment = build(:payment, amount_cents: 1_00, classification: :general_services)
      expect(payment.requires_tax_form).to be true
    end

    it "is false for a payment that isn't tax reportable, regardless of amount" do
      payment = build(:payment, amount_cents: 100_000, classification: :goods)
      expect(payment.requires_tax_form).to be false
    end
  end

  describe "acceptance reminders" do
    let(:payee) { create(:payee) }

    def create_payment(payable:, payout_method:)
      payment = build(:payment, payee:)
      legal_entity = double("LegalEntity", payable?: payable, default_payout_method: payout_method, managed?: false).as_null_object
      allow(payment).to receive(:legal_entity).and_return(legal_entity)
      allow_any_instance_of(Payment::Attempt).to receive(:create_transfer!)
      allow_any_instance_of(Payment::Attempt).to receive(:legal_entity_payable)
      payment.save!
      payment
    end

    it "schedules one reminder per day in the cadence while onboarding is outstanding" do
      expect { create_payment(payable: false, payout_method: nil) }
        .to have_enqueued_job(Payment::AcceptanceReminderJob)
        .exactly(Payment::ACCEPTANCE_REMINDER_DAYS.count).times
    end

    it "does not schedule reminders once the recipient is ready to be paid" do
      expect { create_payment(payable: true, payout_method: create(:legal_entity_payout_method)) }
        .not_to have_enqueued_job(Payment::AcceptanceReminderJob)
    end

    context "for a managed legal entity" do
      let_it_be(:user) { create(:user) }
      let_it_be(:event) { create(:event) }
      let_it_be(:managed) { create(:legal_entity, :person, managing_event: event) }
      let(:payee) { create(:payee, event:, legal_entity: managed, email: user.email) }

      before do
        managed.payout_methods.create!(
          details: LegalEntity::PayoutMethod::AchTransfer.create!(account_number: "87654321", routing_number: "021000021"),
          default: true
        )
        allow_any_instance_of(Payment::Attempt).to receive(:create_transfer!)
        allow_any_instance_of(Payment::Attempt).to receive(:legal_entity_payable)
      end

      it "schedules reminders while the recipient hasn't chosen who's being paid" do
        expect { create(:payment, payee:) }
          .to have_enqueued_job(Payment::AcceptanceReminderJob)
          .exactly(Payment::ACCEPTANCE_REMINDER_DAYS.count).times
      end

      it "schedules reminders while the linked entity's tax information is outstanding" do
        managed.link_tax_legal_entity!(user.personal_legal_entity)

        expect { create(:payment, payee: payee.reload) }
          .to have_enqueued_job(Payment::AcceptanceReminderJob)
          .exactly(Payment::ACCEPTANCE_REMINDER_DAYS.count).times
      end

      it "does not schedule reminders once the linked entity is payable" do
        personal = user.personal_legal_entity
        create(:tax_form, :completed, legal_entity: personal, tin_hash: "abc", tin_verified: true)
        managed.link_tax_legal_entity!(personal)

        expect { create(:payment, payee: payee.reload) }
          .not_to have_enqueued_job(Payment::AcceptanceReminderJob)
      end

      it "does not schedule reminders when nothing needs a tax form" do
        expect { create(:payment, payee:, classification: :goods) }
          .not_to have_enqueued_job(Payment::AcceptanceReminderJob)
      end
    end
  end

  describe "Tax::Form integration" do
    # Full-stack: real DB objects, no doubles. Verifies that marking a tax form
    # completed triggers the correct payment-processing path.

    # :person avoids the LegalEntity after_create :send_tax_form! hook (which
    # hits an external API for business entities).
    let_it_be(:legal_entity) { create(:legal_entity, :person) }
    let(:payee) { create(:payee, legal_entity:) }

    # Form is in :sent state with TIN matching already verified — payable? will
    # pass once the form transitions to :completed.
    let!(:tax_form) do
      legal_entity.tax_forms.create!(
        external_service: :taxbandits,
        aasm_state: "sent",
        taxbandits_tin_matching_status: "success"
      )
    end

    # The payment's after_create sees an unpayable entity (form is :sent, not
    # :completed) and would send the missing_tax_information mailer. Suppress it
    # globally; individual tests override when asserting specific mailer calls.
    before { allow(PaymentMailer).to receive(:with).and_return(double.as_null_object) }

    # $1,000 and tax reportable (the factory default) so this payment actually
    # requires a completed tax form — see "Payment#requires_tax_form" below.
    let!(:payment) { create(:payment, payee:, amount_cents: 100_000) }

    context "when the tax form is completed and the entity becomes payable" do
      context "with a default payout method" do
        let_it_be(:payout_method) { create(:legal_entity_payout_method, legal_entity:, default: true) }

        before { allow_any_instance_of(Payment::Attempt).to receive(:create_transfer!) }

        it "creates a payment attempt" do
          expect { tax_form.mark_completed! }.to change { payment.attempts.reload.count }.by(1)
        end

        it "uses the default payout method for the attempt" do
          tax_form.mark_completed!
          expect(payment.attempts.reload.last.payout_method).to eq payout_method
        end
      end

      context "without a default payout method" do
        it "does not create a payment attempt" do
          expect { tax_form.mark_completed! }.not_to(change { payment.attempts.count })
        end
      end
    end

    context "when the tax form is completed but the entity is not payable (TIN banned)" do
      before { legal_entity.update!(banned_reason: "confirmed fraud") }

      it "does not create any payment attempt" do
        expect { tax_form.mark_completed! }.not_to(change { payment.attempts.count })
      end

      it "does not send any payment-related mailer" do
        expect(PaymentMailer).not_to receive(:with)
        tax_form.mark_completed!
      end
    end
  end

  describe ".awaiting_transfer" do
    it "is the payments a transfer can still be made for" do
      waiting = create(:payment, payee:)
      bounced = create(:payment, :sent, payee:)
      create(:payment_attempt, :failed, payment: bounced)
      in_flight = create(:payment, :sent, payee:)
      create(:payment_attempt, :sent, payment: in_flight)
      create(:payment, :rejected, payee:)
      create(:payment, :successful, payee:)

      expect(described_class.awaiting_transfer).to contain_exactly(waiting, bounced)
    end
  end

  describe "#retryable?" do
    before { payment.save! }

    it "needs a transfer that fell through" do
      expect(payment).not_to be_retryable

      attempt = create(:payment_attempt, :sent, payment:)
      expect(payment.reload).not_to be_retryable

      attempt.update_columns(aasm_state: "failed")
      expect(payment.reload).to be_retryable

      %w[canceled rejected].each do |state|
        payment.update_columns(aasm_state: state)
        expect(payment.reload).not_to be_retryable
      end
    end
  end

  describe "#retry!" do
    let_it_be(:payout_method) { create(:legal_entity_payout_method) }
    let(:payment) do
      p = build(:payment, payee: create(:payee))
      # Save with payable: false so after_create sends a mailer (suppressed by
      # the outer before) rather than creating an attempt that would conflict
      # with the factory-created attempts set up in each context.
      stub_legal_entity(p, payable: false, payout_method: nil)
      p.save!
      p
    end

    before do
      allow_any_instance_of(Payment::Attempt).to receive(:create_transfer!)
      allow_any_instance_of(Payment::Attempt).to receive(:legal_entity_payable)
      stub_legal_entity(payment, payable: true, payout_method:)
    end

    context "when all previous attempts have failed" do
      before { create(:payment_attempt, payment:, aasm_state: "failed") }

      it "creates a new attempt" do
        expect { payment.retry! }.to change { payment.attempts.count }.by(1)
      end

      it "uses the default payout method for the new attempt" do
        payment.retry!
        expect(payment.attempts.last.payout_method).to eq payout_method
      end

      it "runs inside a lock" do
        expect(payment).to receive(:with_lock).and_call_original
        payment.retry!
      end
    end

    context "when the payment has been rejected" do
      before { payment.update_columns(aasm_state: "rejected") }

      it "raises ArgumentError" do
        expect { payment.retry! }.to raise_error(ArgumentError, /rejected/)
      end
    end

    context "when at least one attempt has not failed" do
      before { create(:payment_attempt, payment:, aasm_state: "pending") }

      it "raises ArgumentError" do
        expect { payment.retry! }.to raise_error(ArgumentError, /all attempts must be failed, rejected, or canceled/)
      end
    end

    context "when there is no default payout method" do
      before do
        create(:payment_attempt, payment:, aasm_state: "failed")
        stub_legal_entity(payment, payable: true, payout_method: nil)
      end

      it "raises ArgumentError" do
        expect { payment.retry! }.to raise_error(ArgumentError, /default payout method is missing/)
      end
    end
  end

  describe "#latest_payout" do
    it "returns the newest attempt's payout after a failed transfer is retried" do
      payment.save!
      failed_payout, retried_payout = create_list(:ach_transfer, 2, event: create(:event, :with_positive_balance))
      create(:payment_attempt, :ach, :failed, payment:, payout: failed_payout, created_at: 2.days.ago)
      create(:payment_attempt, :ach, :under_review, payment:, payout: retried_payout, created_at: 1.day.ago)

      expect(payment.reload.latest_payout).to eq(retried_payout)
    end
  end

  describe ".awaiting_retry" do
    def payment_in(state)
      create(:payment, aasm_state: state)
    end

    def attempt_for(payment, state, created_at:)
      create(:payment_attempt, payment:, aasm_state: state, created_at:)
    end

    it "includes sent payments whose latest attempt failed" do
      payment = payment_in("sent")
      attempt_for(payment, "failed", created_at: 1.hour.ago)

      expect(Payment.awaiting_retry).to contain_exactly(payment)
    end

    it "includes payments pending on the legal entity whose latest attempt failed" do
      payment = payment_in("pending_legal_entity")
      attempt_for(payment, "failed", created_at: 1.hour.ago)

      expect(Payment.awaiting_retry).to contain_exactly(payment)
    end

    it "excludes payments that have been reattempted since the failure" do
      payment = payment_in("sent")
      attempt_for(payment, "failed", created_at: 2.hours.ago)
      attempt_for(payment, "sent", created_at: 1.hour.ago)

      expect(Payment.awaiting_retry).to be_empty
    end

    it "includes payments whose latest attempt failed after an earlier failure" do
      payment = payment_in("sent")
      attempt_for(payment, "failed", created_at: 2.hours.ago)
      attempt_for(payment, "failed", created_at: 1.hour.ago)

      expect(Payment.awaiting_retry).to contain_exactly(payment)
    end

    it "treats the last attempt created as the latest when timestamps are identical" do
      created_at = 1.hour.ago

      failed_last = payment_in("sent")
      attempt_for(failed_last, "rejected", created_at:)
      attempt_for(failed_last, "failed", created_at:)

      failed_first = payment_in("sent")
      attempt_for(failed_first, "failed", created_at:)
      attempt_for(failed_first, "sent", created_at:)

      expect(Payment.awaiting_retry).to contain_exactly(failed_last)
    end

    it "excludes payments whose latest attempt was rejected" do
      payment = payment_in("pending_legal_entity")
      attempt_for(payment, "failed", created_at: 2.hours.ago)
      attempt_for(payment, "rejected", created_at: 1.hour.ago)

      expect(Payment.awaiting_retry).to be_empty
    end

    it "ignores soft-deleted attempts" do
      payment = payment_in("sent")
      attempt_for(payment, "failed", created_at: 2.hours.ago)
      attempt_for(payment, "sent", created_at: 1.hour.ago).destroy

      expect(Payment.awaiting_retry).to contain_exactly(payment)
    end

    it "excludes payments without any attempts" do
      payment_in("pending_legal_entity")

      expect(Payment.awaiting_retry).to be_empty
    end

    %w[under_review successful rejected canceled].each do |state|
      it "excludes #{state} payments even when their latest attempt failed" do
        payment = payment_in(state)
        attempt_for(payment, "failed", created_at: 1.hour.ago)

        expect(Payment.awaiting_retry).to be_empty
      end
    end
  end

  describe "validations" do
    it "is valid with a positive amount and a purpose" do
      expect(payment).to be_valid
    end

    it "rejects a zero amount" do
      payment.amount_cents = 0
      expect(payment).not_to be_valid
      expect(payment.errors[:amount_cents]).to be_present
    end

    it "rejects a negative amount" do
      payment.amount_cents = -100
      expect(payment).not_to be_valid
      expect(payment.errors[:amount_cents]).to be_present
    end

    it "rejects a blank purpose" do
      payment.purpose = " "
      expect(payment).not_to be_valid
      expect(payment.errors[:purpose]).to be_present
    end
  end

end
