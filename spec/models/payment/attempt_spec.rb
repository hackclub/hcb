# frozen_string_literal: true

require "rails_helper"

RSpec.describe Payment::Attempt, type: :model do
  subject(:attempt) { build(:payment_attempt) }

  describe "#other_attempts_failed validation" do
    let_it_be(:payment) { create(:payment) }

    context "when all sibling attempts are failed" do
      before { create(:payment_attempt, payment:, aasm_state: "failed") }

      it "allows creating a new attempt" do
        new_attempt = build(:payment_attempt, payment:)
        expect(new_attempt).to be_valid
      end
    end

    context "when a sibling attempt is not failed" do
      before { create(:payment_attempt, payment:, aasm_state: "pending") }

      it "is invalid" do
        new_attempt = build(:payment_attempt, payment:)
        expect(new_attempt).not_to be_valid
        expect(new_attempt.errors[:base]).to include(/all other attempts for this payment must be failed/)
      end
    end

    context "on the very first attempt for a payment" do
      it "is valid (no siblings to check)" do
        attempt = build(:payment_attempt, payment:)
        expect(attempt).to be_valid
      end
    end
  end

  describe "#failed_successful_attempts_frozen validation" do
    context "when updating a failed attempt without changing state" do
      let(:attempt) { create(:payment_attempt, aasm_state: "failed") }

      it "is invalid" do
        attempt.valid?(:update)
        expect(attempt.errors[:base]).to include(/failed, successful, rejected, or canceled payment attempts cannot be updated/)
      end
    end

    context "when transitioning a sent attempt to failed" do
      let(:attempt) { create(:payment_attempt, aasm_state: "sent") }

      it "is valid because aasm_state is changing" do
        attempt.aasm_state = "failed"
        expect(attempt.valid?(:update)).to be true
      end
    end

    context "when updating a successful attempt without changing state" do
      let(:attempt) { create(:payment_attempt, aasm_state: "successful") }

      it "is invalid" do
        attempt.valid?(:update)
        expect(attempt.errors[:base]).to include(/failed, successful, rejected, or canceled payment attempts cannot be updated/)
      end
    end
  end

  describe "AASM" do
    describe "#mark_under_review!" do
      it "requires a payout to be present" do
        attempt.save!
        attempt.payout = nil
        expect { attempt.mark_under_review! }.to raise_error(AASM::InvalidTransition)
      end

      it "transitions to under_review when payout is set" do
        attempt.save!
        allow(attempt).to receive(:payout).and_return(double(present?: true, class: AchTransfer))
        attempt.mark_under_review!
        expect(attempt).to be_under_review
      end

      it "calls mark_under_review! on the parent payment" do
        attempt.save!
        allow(attempt).to receive(:payout).and_return(double(present?: true, class: AchTransfer))
        expect(attempt.payment).to receive(:mark_under_review!)
        attempt.mark_under_review!
      end
    end

    describe "#mark_sent!" do
      let(:ledger_amount_cents) { -attempt.payment.amount_cents }
      let(:payout) { AchTransfer.new }

      before do
        attempt.save!
        attempt.update_columns(aasm_state: "under_review")
        # The mark_sent after block calls payment.mark_sent!; stub it so we
        # don't have to put the payment into under_review state as well.
        allow(attempt.payment).to receive(:mark_sent!)
        allow(payout).to receive(:ledger_item).and_return(double("ledger_item", amount_cents: ledger_amount_cents))
        allow(attempt).to receive(:payout).and_return(payout)
      end

      it "transitions to sent" do
        attempt.mark_sent!
        expect(attempt).to be_sent
      end

      it "calls mark_sent! on the parent payment" do
        expect(attempt.payment).to receive(:mark_sent!)
        attempt.mark_sent!
      end

      it "records that there was no fee" do
        attempt.mark_sent!
        expect(attempt.reload.fee_cents).to eq(0)
      end

      it "does not send the fee email when there is no fee" do
        expect(Payment::AttemptMailer).not_to receive(:with)
        attempt.mark_sent!
      end

      it "does not send the fee email for a non-Wise payout that cost more than the payment amount" do
        allow(payout.ledger_item).to receive(:amount_cents).and_return(-(attempt.payment.amount_cents + 5_00))
        expect(Payment::AttemptMailer).not_to receive(:with)
        attempt.mark_sent!
      end

      context "when a Wise transfer cost more than the payment amount" do
        subject(:attempt) { build(:payment_attempt, :wise) }

        let(:payout) { WiseTransfer.new(usd_amount_cents: attempt.payment.amount_cents + 5_00) }

        it "sends the fee email with the difference" do
          mail = double("mail", deliver_later: true)
          expect(Payment::AttemptMailer).to receive(:with).with(attempt:, fee: 5_00).and_return(double(sent_with_fee: mail))
          attempt.mark_sent!
          expect(mail).to have_received(:deliver_later)
        end

        it "records the fee" do
          allow(Payment::AttemptMailer).to receive(:with).and_return(double(sent_with_fee: double(deliver_later: true)))
          attempt.mark_sent!
          expect(attempt.reload.fee_cents).to eq(5_00)
        end

        # The ledger item is only re-mapped after commit, so during mark_sent
        # it still holds the amount quoted when the transfer was created.
        context "when the ledger item still holds an outdated quote" do
          let(:ledger_amount_cents) { -(attempt.payment.amount_cents - 64) }

          it "uses the transfer's USD amount and doesn't report a negative fee" do
            expect(Rails.error).not_to receive(:unexpected)
            mail = double("mail", deliver_later: true)
            expect(Payment::AttemptMailer).to receive(:with).with(attempt:, fee: 5_00).and_return(double(sent_with_fee: mail))
            attempt.mark_sent!
            expect(attempt.reload.fee_cents).to eq(5_00)
          end
        end
      end
    end

    describe "#calculate_fee_cents" do
      it "is zero for a payout that never carries a fee" do
        allow(attempt).to receive(:payout).and_return(AchTransfer.new)
        expect(attempt.calculate_fee_cents).to eq(0)
      end

      context "with a Wise transfer" do
        subject(:attempt) { build(:payment_attempt, :wise) }

        let(:payout) { WiseTransfer.new }

        before { allow(attempt).to receive(:payout).and_return(payout) }

        it "is the difference between what the transfer cost and the payment amount" do
          payout.usd_amount_cents = attempt.payment.amount_cents + 5_00
          expect(attempt.calculate_fee_cents).to eq(5_00)
        end

        it "is nil when the transfer has no USD amount" do
          expect(attempt.calculate_fee_cents).to be_nil
        end
      end
    end

    describe "#mark_successful!" do
      before do
        attempt.save!
        attempt.update_columns(aasm_state: "sent")
        allow(attempt.payment).to receive(:mark_successful!)
      end

      it "transitions to successful" do
        attempt.mark_successful!
        expect(attempt).to be_successful
      end

      it "calls mark_successful! on the parent payment" do
        expect(attempt.payment).to receive(:mark_successful!)
        attempt.mark_successful!
      end
    end

    describe "#mark_failed!" do
      let(:attempt) { create(:payment_attempt, aasm_state: "sent") }
      let(:payout)  { double("payout", class: AchTransfer) }
      let(:receipt) { double("receipt") }

      before do
        allow(attempt).to receive(:payout).and_return(payout)
        allow(payout).to receive(:receipts).and_return([receipt])
        allow(receipt).to receive(:update!)
        # Suppress both mailer chains (failed_creator + failed_payee) by default.
        allow(Payment::AttemptMailer).to receive(:with).and_return(double.as_null_object)
      end

      it "transitions to failed" do
        attempt.mark_failed!
        expect(attempt).to be_failed
      end

      it "delivers the failed_creator mailer" do
        mail = double("mail", deliver_later: true)
        mailer_double = double.as_null_object
        allow(mailer_double).to receive(:failed_creator).and_return(mail)
        allow(Payment::AttemptMailer).to receive(:with).and_return(mailer_double)
        attempt.mark_failed!
        expect(mail).to have_received(:deliver_later)
      end

      it "delivers the failed_payee mailer" do
        mail = double("mail", deliver_later: true)
        mailer_double = double.as_null_object
        allow(mailer_double).to receive(:failed_payee).and_return(mail)
        allow(Payment::AttemptMailer).to receive(:with).and_return(mailer_double)
        attempt.mark_failed!
        expect(mail).to have_received(:deliver_later)
      end

      it "schedules a reminder for each day in the cadence" do
        freeze_time do
          attempt.mark_failed!

          Payment::Attempt::FAILURE_REMINDER_DAYS.each do |days|
            expect(Payment::FailureReminderJob).to have_been_enqueued.with(attempt).at(days.days.from_now)
          end
        end
      end

      it "tells the payee when the payment will expire" do
        freeze_time do
          attempt.mark_failed!

          expect(Payment::AttemptMailer).to have_received(:with).with(attempt:, reason: nil, expires_at: 90.days.from_now)
        end
      end

      it "accepts an optional reason" do
        expect { attempt.mark_failed!(reason: "Receipt is insufficient for this payment") }.not_to raise_error
      end

      it "passes the reason to the failed_payee mailer" do
        attempt.mark_failed!(reason: "Account closed")
        expect(Payment::AttemptMailer).to have_received(:with).with(hash_including(attempt:, reason: "Account closed"))
      end

      it "leaves the payment's state alone when the attempt was already sent" do
        attempt.payment.update_columns(aasm_state: "sent")
        attempt.mark_failed!
        expect(attempt.payment.reload).to be_sent
      end

      context "when the attempt fails before its transfer is created" do
        let(:attempt) { create(:payment_attempt, aasm_state: "pending") }

        it "leaves the payment pending the legal entity" do
          expect(attempt.payment).to be_pending_legal_entity
          attempt.mark_failed!
          expect(attempt).to be_failed
          expect(attempt.payment.reload).to be_pending_legal_entity
        end
      end

      context "when the attempt fails while under review" do
        let(:attempt) { create(:payment_attempt, aasm_state: "under_review") }

        before do
          attempt.payment.update_columns(aasm_state: "under_review")
          allow(PaymentMailer).to receive(:with).and_return(double.as_null_object)
        end

        it "moves the payment to sent so it can be retried" do
          attempt.mark_failed!
          expect(attempt).to be_failed
          expect(attempt.payment.reload).to be_sent
        end

        it "does not send the payment's sent email" do
          attempt.mark_failed!
          expect(PaymentMailer).not_to have_received(:with)
        end
      end
    end
  end

  describe "#payout_sent!" do
    let(:attempt) { create(:payment_attempt, aasm_state: state) }

    before { allow(Rails.error).to receive(:unexpected) }

    context "when the attempt is under review" do
      let(:state) { "under_review" }

      it "marks the attempt as sent" do
        expect(attempt).to receive(:mark_sent!)
        attempt.payout_sent!
        expect(Rails.error).not_to have_received(:unexpected)
      end
    end

    %w[sent successful].each do |already_sent_state|
      context "when the attempt is already #{already_sent_state}" do
        let(:state) { already_sent_state }

        it "does nothing" do
          attempt.payout_sent!
          expect(attempt.reload.aasm_state).to eq(already_sent_state)
          expect(Rails.error).not_to have_received(:unexpected)
        end
      end
    end

    %w[pending failed rejected canceled].each do |diverged_state|
      context "when the attempt is #{diverged_state}" do
        let(:state) { diverged_state }

        it "reports the mismatch without changing the attempt" do
          attempt.payout_sent!
          expect(attempt.reload.aasm_state).to eq(diverged_state)
          expect(Rails.error).to have_received(:unexpected).with(/payment attempt #{attempt.id} is #{diverged_state}/)
        end
      end
    end

    describe "#mark_canceled!" do
      it "cancels a payment's pending Wise transfer" do
        payment = create(:payment, :under_review, :gbp)
        transfer = WiseTransfer.create!(
          event: payment.event,
          user: payment.creator,
          amount_cents: payment.amount_cents,
          currency: "GBP",
          recipient_country: "GB",
          recipient_name: "Fiona Hackworth",
          recipient_email: "fiona@example.com",
          payment_for: "Event venue",
          recipient_birthday: "01/15/1990",
          # Set so the after_create hook doesn't fetch a live exchange rate.
          quoted_usd_amount_cents: 130_00
        )
        attempt = create(:payment_attempt, :wise, :under_review, payment:, payout: transfer)

        payment.mark_canceled!(payment.creator)

        expect(payment.reload).to be_canceled
        expect(attempt.reload).to be_canceled
        expect(transfer.reload).to be_rejected
        expect(transfer.canonical_pending_transaction).to be_declined
      end
    end
  end

  describe "#transfer_matches_payout_method validation" do
    {
      check_payout_method_details: IncreaseCheck,
      ach_transfer_payout_method_details: AchTransfer,
      wire_payout_method_details: Wire,
      wise_transfer_payout_method_details: WiseTransfer,
    }.each do |details_factory, payout_class|
      context "with #{details_factory} and the matching #{payout_class} payout" do
        it "is valid" do
          payout_method = build(:legal_entity_payout_method, details: build(details_factory))
          attempt = build(:payment_attempt, payout_method:)
          allow(attempt).to receive(:payout).and_return(double("payout", present?: true, class: payout_class))
          attempt.valid?
          expect(attempt.errors[:base]).not_to include("transfer type must match payout method")
        end
      end
    end

    context "when the payout class does not match the payout method" do
      it "adds an error" do
        payout_method = build(:legal_entity_payout_method, details: build(:check_payout_method_details))
        attempt = build(:payment_attempt, payout_method:)
        allow(attempt).to receive(:payout).and_return(double("payout", present?: true, class: AchTransfer))
        attempt.valid?
        expect(attempt.errors[:base]).to include("transfer type must match payout method")
      end
    end

    context "when payout is absent" do
      it "is valid (skips the check)" do
        payout_method = build(:legal_entity_payout_method, details: build(:check_payout_method_details))
        attempt = build(:payment_attempt, payout_method:)
        allow(attempt).to receive(:payout).and_return(nil)
        attempt.valid?
        expect(attempt.errors[:base]).not_to include("transfer type must match payout method")
      end
    end
  end

  describe "after_create create_transfer! with a real transfer" do
    let_it_be(:payment) { create(:payment) }
    let_it_be(:payout_method) { create(:legal_entity_payout_method) }

    def create_attempt
      attempt = Payment::Attempt.new(payment:, payout_method:)
      allow(attempt).to receive(:legal_entity_payable)
      allow(attempt).to receive(:legal_entity).and_return(double("legal_entity", name: "Chris Legalname", default_payout_method: payout_method))
      attempt.save!
      attempt
    end

    before do
      allow(Payment::AttemptMailer).to receive(:with).and_return(double.as_null_object)
      allow(PaymentMailer).to receive(:with).and_return(double.as_null_object)
      allow(ColumnService).to receive(:get).and_return({ "full_name" => "Test Bank" })
      allow(Rails.error).to receive(:report)
    end

    context "when the transfer is created successfully" do
      before { allow_any_instance_of(Event).to receive(:balance_available_v2_cents).and_return(1_000_000) }

      it "links the transfer and the attempt" do
        attempt = create_attempt
        transfer = attempt.reload.payout

        expect(transfer).to be_a(AchTransfer)
        expect(transfer.reload.payment_attempt).to eq(attempt)
        expect(attempt).to be_under_review
      end

      it "copies the payment's receipts onto the transfer's ledger item once everything has committed" do
        ReceiptService::Create.new(
          receiptable: payment,
          uploader: payment.creator,
          attachments: [file_fixture("receipt.png")],
          upload_method: :payment_page
        ).run!

        # Attempts are created inside their callers' transactions, before the
        # transfer's ledger item exists.
        attempt = nil
        ActiveRecord::Base.transaction do
          attempt = create_attempt
          expect(Receipt.where(receiptable: payment).count).to eq(1)
          expect(Receipt.count).to eq(1)
        end

        hcb_code = attempt.reload.payout.local_hcb_code.reload
        expect(hcb_code.ledger_item).to be_present
        expect(hcb_code.ledger_item.receipts.count).to eq(1)
        expect(Receipt.where(receiptable: hcb_code)).to be_empty
      end
    end

    context "with a wire under the wire minimum" do
      let(:payout_method) { create(:legal_entity_payout_method_wire, details: build(:wire_payout_method_details)) }

      before do
        allow_any_instance_of(Event).to receive(:balance_available_v2_cents).and_return(1_000_000)
        allow(ColumnService).to receive(:get).and_return({ "country_code" => "GB" })
      end

      it "creates the wire and charges the small wire fee" do
        expect(payment.creator).not_to be_admin
        expect(payment.amount_cents).to be < payment.event.minimum_wire_amount_cents

        attempt = create_attempt.reload

        expect(attempt).to be_under_review
        expect(attempt.payout).to be_a(Wire)
        expect(attempt.calculate_fee_cents).to eq(Wire::SMALL_WIRE_FEE_AMOUNT_CENTS)
      end

      it "has no fee when the organization is exempt from the minimum" do
        Flipper.enable(:exempt_from_wire_minimum, payment.event)

        attempt = create_attempt.reload

        expect(attempt.payout).to be_a(Wire)
        expect(attempt.calculate_fee_cents).to eq(0)
      end
    end

    context "when building the transfer raises" do
      before { allow(payout_method).to receive(:create_transfer).and_raise(StandardError, "boom") }

      it "persists the attempt as failed without a payout" do
        attempt = create_attempt

        expect(attempt).to be_persisted
        expect(attempt.reload).to be_failed
        expect(attempt.payout).to be_nil
        expect(payment.attempts.reload).to eq([attempt])
      end
    end

    context "when the transfer fails validation" do
      before { allow_any_instance_of(Event).to receive(:balance_available_v2_cents).and_return(0) }

      it "persists the attempt as failed without a payout" do
        attempt = create_attempt

        expect(attempt.reload).to be_failed
        expect(attempt.payout).to be_nil
        expect(AchTransfer.count).to eq(0)
      end
    end

    context "when a step after saving the transfer raises" do
      before do
        allow_any_instance_of(Event).to receive(:balance_available_v2_cents).and_return(1_000_000)
        allow_any_instance_of(Payment::Attempt).to receive(:mark_under_review!).and_raise(StandardError, "boom")
      end

      it "rolls back the transfer and persists the attempt as failed" do
        expect { @attempt = create_attempt }.not_to change(AchTransfer, :count)

        expect(@attempt.reload).to be_failed
        expect(@attempt.payout).to be_nil
        expect(payment.reload).to be_pending_legal_entity
      end
    end
  end

  describe "after_create create_transfer!" do
    # These tests exercise the branching on payout_method.details type.
    # We call create_transfer! directly to avoid triggering Rails' save
    # machinery on association doubles. We stub payout_method.create_transfer
    # so external-service calls inside each branch are skipped.

    def build_attempt_with_payout_method(payout_method)
      attempt = build(:payment_attempt)
      # Override the factory's create_transfer! stub so the real method runs
      # when called directly via attempt.send(:create_transfer!).
      allow(attempt).to receive(:create_transfer!).and_call_original
      payment_double = double("payment").as_null_object
      allow(attempt).to receive(:legal_entity).and_return(double("legal_entity", name: "Chris Legalname", default_payout_method: payout_method))
      allow(attempt).to receive(:payment).and_return(payment_double)
      # Stub the external-service boundary directly so each branch skips real
      # API calls; we only care that mark_under_review! is called at the end.
      transfer_double = double("transfer", save!: true, "payment_attempt=": nil, reload_ledger_item: double("ledger_item"))
      allow(payout_method).to receive(:create_transfer).and_return(transfer_double)
      allow(attempt).to receive(:payout=)
      allow(attempt).to receive(:save!)
      allow(Receipt).to receive(:reupload)
      attempt
    end

    shared_examples "a transfer creator" do |details_class|
      it "calls mark_under_review! after creating the transfer" do
        payout_method = build(:legal_entity_payout_method, details: build(details_class))
        attempt = build_attempt_with_payout_method(payout_method)
        expect(attempt).to receive(:mark_under_review!)
        attempt.send(:create_transfer!)
      end

      it "sends the payout under the legal entity's name, not the payee's display name" do
        payout_method = build(:legal_entity_payout_method, details: build(details_class))
        attempt = build_attempt_with_payout_method(payout_method)
        allow(attempt).to receive(:mark_under_review!)
        expect(payout_method).to receive(:create_transfer).with(anything, hash_including(recipient_name: "Chris Legalname"))
        attempt.send(:create_transfer!)
      end
    end

    context "with a Check payout method" do
      include_examples "a transfer creator", :check_payout_method_details
    end

    context "with an AchTransfer payout method" do
      include_examples "a transfer creator", :ach_transfer_payout_method_details
    end

    context "with a Wire payout method" do
      include_examples "a transfer creator", :wire_payout_method_details
    end

    context "with a WiseTransfer payout method" do
      include_examples "a transfer creator", :wise_transfer_payout_method_details
    end

    context "with an unsupported payout method type" do
      it "raises ArgumentError" do
        # Pass a real payout_method to the factory, then stub details to return
        # an unrecognised type — avoids passing an RSpec double to FactoryBot.
        payout_method = build(:legal_entity_payout_method)
        allow(payout_method).to receive(:details).and_return(double("UnknownMethod"))
        attempt = build_attempt_with_payout_method(payout_method)
        expect { attempt.send(:create_transfer!) }.to raise_error(ArgumentError, /unsupported payout method/)
      end
    end

    it "calls Receipt.reupload to transfer payment receipts to the new transfer's ledger item after the transaction commits" do
      payout_method = build(:legal_entity_payout_method, details: build(:check_payout_method_details))
      attempt = build(:payment_attempt)
      allow(attempt).to receive(:create_transfer!).and_call_original
      allow(attempt).to receive(:safely).and_yield
      allow(attempt).to receive(:save!)
      allow(attempt).to receive(:mark_under_review!)
      allow(attempt).to receive(:payout=)

      payee_dbl = double("payee", display_name: "Alice", email: "alice@example.com")
      ledger_item = double("ledger_item")
      check = double("check", save!: nil, "payment_attempt=": nil, reload_ledger_item: ledger_item)
      checks_rel = double("checks_rel", build: check)
      event_dbl  = double("event", increase_checks: checks_rel)
      payment_dbl = double("payment",
                           payee: payee_dbl,
                           event: event_dbl,
                           purpose: "Test purpose",
                           amount_cents: 10_000,
                           currency: "USD",
                           creator: double("creator"))
      allow(attempt).to receive(:legal_entity).and_return(double("legal_entity", name: "Alice Legalname", default_payout_method: payout_method))
      allow(attempt).to receive(:payment).and_return(payment_dbl)

      allow(User).to receive(:system_user).and_return(double("system_user"))
      expect(Receipt).to receive(:reupload).with(old_receiptable: payment_dbl, new_receiptable: ledger_item)
      attempt.send(:create_transfer!)
    end
  end
end
