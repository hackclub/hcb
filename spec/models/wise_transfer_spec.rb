# frozen_string_literal: true

require "rails_helper"

RSpec.describe WiseTransfer do
  def build_instance(**attrs)
    described_class.new(
      **attrs,
      # Everything below shouldn't be required but we have validation code that
      # assumes these attributes are present.
      event: build(:event),
      recipient_country: :CA
    )
  end

  describe "#wise_id" do
    it "is optional" do
      instance = build_instance(wise_id: nil)
      instance.validate
      expect(instance.errors[:wise_id]).to be_empty
    end

    it "is required if the wise transfer is marked as sent or deposited" do
      ["sent", "deposited"].each do |aasm_state|
        instance = build_instance(wise_id: nil, aasm_state:)
        instance.validate

        expect(instance.errors[:wise_id]).to(
          eq(["can't be blank"]),
          "wise transfer with aasm state #{aasm_state.inspect} should require wise_id"
        )
      end
    end

    it "must be a number" do
      instance = build_instance(wise_id: "NOPE")
      instance.validate
      expect(instance.errors[:wise_id]).to eq(["is not a valid Wise ID"])

      instance.wise_id = "\t1234567890 "
      instance.validate
      expect(instance.errors[:wise_id]).to be_empty
      expect(instance.wise_id).to eq("1234567890")
    end

    it "is automatically normalized from a URL" do
      instance = build_instance(wise_id: " https://wise.com/transactions/activities/by-resource/TRANSFER/1234567890\n")
      instance.validate
      expect(instance.errors[:wise_id]).to be_empty
      expect(instance.wise_id).to eq("1234567890")

      instance.wise_id = "https://wise.com/success/transfer/0987654321"
      instance.validate
      expect(instance.errors[:wise_id]).to be_empty
      expect(instance.wise_id).to eq("0987654321")

      instance.wise_id = "https://wise.com/transactions/activities/by-resource/TRANSFER/1122334455?origin=activity-list"
      instance.validate
      expect(instance.errors[:wise_id]).to be_empty
      expect(instance.wise_id).to eq("1122334455")
    end
  end

  describe "#mark_failed!" do
    include ActiveJob::TestHelper

    def create_deposited_transfer
      transfer = described_class.create!(
        event: create(:event),
        user: create(:user),
        aasm_state: "deposited",
        amount_cents: 100_00,
        currency: "GBP",
        recipient_country: "GB",
        recipient_name: "Fiona Hackworth",
        recipient_email: "fiona@example.com",
        payment_for: "Reimbursement",
        wise_id: "1234567",
        wise_recipient_id: "0199a1f0-7c3a-4a0b-9b2e-6d1f8a3c5e47",
        quoted_usd_amount_cents: 130_00,
        usd_amount_cents: 130_00
      )
      outgoing = create(:canonical_transaction, amount_cents: -130_00)
      CanonicalPendingTransactionService::Settle.new(canonical_transaction: outgoing, canonical_pending_transaction: transfer.canonical_pending_transaction).run!
      transfer
    end

    # Payout holdings create a pending transaction on the clearinghouse event
    # on create, so insert one directly, as other specs do.
    def attach_payout_holding(transfer, aasm_state: "sent")
      report = create(:reimbursement_report, aasm_state: :reimbursed)
      Reimbursement::PayoutHolding.insert_all([{
                                                reimbursement_reports_id: report.id, amount_cents: 130_00, wise_transfer_id: transfer.id,
                                                aasm_state:, created_at: Time.current, updated_at: Time.current
                                              }])
      Reimbursement::PayoutHolding.find_by!(wise_transfer_id: transfer.id)
    end

    let!(:system_user) { create(:user, id: User::SYSTEM_USER_ID) }

    it "keeps the payout holding in the clearinghouse without cancelling the report until a refund arrives" do
      transfer = create_deposited_transfer
      payout_holding = attach_payout_holding(transfer)
      expect_any_instance_of(Reimbursement::PayoutHolding).not_to receive(:reverse!)

      expect {
        transfer.mark_failed!("Account closed")
      }.to have_enqueued_mail(ReimbursementMailer, :wise_transfer_failed)
        .with(params: a_hash_including(reason: "Account closed", cancelled: false), args: [])

      expect(transfer.reload).to be_failed
      expect(transfer.return_reason).to eq("Account closed")
      expect(transfer.canonical_pending_transaction.reload).not_to be_declined
      expect(payout_holding.reload).to be_failed
      expect(payout_holding.report.comments).to be_empty
    end

    it "doesn't email about the failure when a refund is being mapped, since the cancellation emails instead" do
      transfer = create_deposited_transfer
      attach_payout_holding(transfer)

      expect {
        transfer.mark_failed!("Account closed", refunded: true)
      }.not_to have_enqueued_mail(ReimbursementMailer, :wise_transfer_failed)

      expect(transfer.reload).to be_failed
      expect(transfer.return_reason).to eq("Account closed")
    end

    describe "#cancel_reimbursement" do
      it "cancels the reimbursement report, returning the funds" do
        transfer = create_deposited_transfer
        payout_holding = attach_payout_holding(transfer)
        transfer.mark_failed!("Account closed", refunded: true)
        reversed = []
        allow_any_instance_of(Reimbursement::PayoutHolding).to receive(:reverse!) { |holding| reversed << holding.id }

        expect {
          transfer.cancel_reimbursement("Account closed", returned: true)
        }.to have_enqueued_mail(ReimbursementMailer, :wise_transfer_failed)
          .with(params: a_hash_including(reason: "Account closed", cancelled: true), args: [])

        expect(reversed).to eq([payout_holding.id])

        report = payout_holding.report
        comment = report.comments.sole
        expect(comment.user).to eq(system_user)
        expect(comment.content).to include("cancelled because the transfer was returned: Account closed")
        expect(comment.content).to include("returned to #{report.event.name} within 1 business day")
      end

      it "doesn't email again when a second refund is mapped onto an already-cancelled report" do
        transfer = create_deposited_transfer
        payout_holding = attach_payout_holding(transfer)
        transfer.mark_failed!("Account closed", refunded: true)
        payout_holding.update_columns(aasm_state: "reversed")

        expect {
          transfer.cancel_reimbursement("Account closed", returned: true)
        }.not_to have_enqueued_mail(ReimbursementMailer, :wise_transfer_failed)

        expect(payout_holding.report.comments).to be_empty
      end

      it "doesn't repeat the failure email to a user who's had it when the report still can't be cancelled" do
        transfer = create_deposited_transfer
        payout_holding = attach_payout_holding(transfer)
        transfer.mark_failed!("Account closed", refunded: true)
        allow_any_instance_of(Reimbursement::PayoutHolding).to receive(:reverse!).and_raise(ArgumentError, "must have settled expense payouts")

        expect {
          transfer.cancel_reimbursement("Account closed", returned: true, already_notified: true)
        }.not_to have_enqueued_mail(ReimbursementMailer, :wise_transfer_failed)

        expect(payout_holding.reload).to be_failed
      end

      it "emails the cancellation to a user who's already had the failure email" do
        transfer = create_deposited_transfer
        attach_payout_holding(transfer)
        transfer.mark_failed!("Account closed", refunded: true)
        allow_any_instance_of(Reimbursement::PayoutHolding).to receive(:reverse!)

        expect {
          transfer.cancel_reimbursement("Account closed", returned: true, already_notified: true)
        }.to have_enqueued_mail(ReimbursementMailer, :wise_transfer_failed)
          .with(params: a_hash_including(cancelled: true), args: [])
      end

      it "does nothing for a transfer that isn't a reimbursement" do
        transfer = create_deposited_transfer

        expect {
          transfer.cancel_reimbursement("Account closed", returned: true)
        }.not_to have_enqueued_mail(ReimbursementMailer, :wise_transfer_failed)
      end
    end

    it "leaves the payout failed for ops to cancel when it can't be cancelled yet, and never retries it" do
      transfer = create_deposited_transfer
      payout_holding = attach_payout_holding(transfer)
      transfer.mark_failed!("Account closed", refunded: true)
      allow_any_instance_of(Reimbursement::PayoutHolding).to receive(:reverse!).and_raise(ArgumentError, "must have settled expense payouts")

      expect {
        transfer.cancel_reimbursement("Account closed", returned: true)
      }.to have_enqueued_mail(ReimbursementMailer, :wise_transfer_failed)
        .with(params: a_hash_including(cancelled: false), args: [])

      expect(payout_holding.reload).to be_failed
      expect(payout_holding).not_to be_awaiting_wise_transfer
      expect(payout_holding.report.comments).to be_empty

      # Unlike a failed wire or ACH, updating the payout method doesn't settle
      # it again for a resend.
      LegalEntity::PayoutMethodService::Update.new(
        legal_entity: payout_holding.report.user.personal_legal_entity,
        details_type: "LegalEntity::PayoutMethod::WiseTransfer",
        details_attrs: {
          address_line1: "1 Main St", address_city: "Toronto", address_state: "ON",
          address_postal_code: "M5V2T6", recipient_country: "CA", currency: "CAD"
        }
      ).run!

      expect(payout_holding.reload).to be_failed
    end

    it "notifies the sender when there's no reimbursement or payment attached" do
      transfer = create_deposited_transfer

      expect {
        transfer.mark_failed!("Account closed")
      }.to have_enqueued_mail(WiseTransferMailer, :notify_failed)

      expect(transfer.reload).to be_failed
    end

    it "doesn't email about a failure that gets rolled back" do
      transfer = create_deposited_transfer

      expect {
        ActiveRecord::Base.transaction do
          transfer.mark_failed!("Account closed")
          raise ActiveRecord::Rollback
        end
      }.not_to have_enqueued_mail(WiseTransferMailer, :notify_failed)

      expect(transfer.reload).to be_deposited
    end

    it "tells the sender the transfer was returned when a refund is being mapped" do
      transfer = create_deposited_transfer

      expect {
        transfer.mark_failed!("Account closed", refunded: true)
      }.to have_enqueued_mail(WiseTransferMailer, :notify_failed)
        .with(params: a_hash_including(returned: true), args: [])
    end
  end

  describe "rejecting and failing" do
    it "can reject, but not fail, a transfer that hasn't been sent yet" do
      ["pending", "approved"].each do |aasm_state|
        instance = build_instance(aasm_state:)

        expect(instance.may_mark_failed?).to be(false), "a #{aasm_state} wise transfer shouldn't be failable"
        expect(instance.may_mark_rejected?).to be(true), "a #{aasm_state} wise transfer should be rejectable"
      end
    end

    it "can fail, but not reject, a transfer once it's been sent" do
      ["sent", "deposited"].each do |aasm_state|
        instance = build_instance(aasm_state:)

        expect(instance.may_mark_failed?).to be(true), "a #{aasm_state} wise transfer should be failable"
        expect(instance.may_mark_rejected?).to be(false), "a #{aasm_state} wise transfer shouldn't be rejectable"
      end
    end
  end

  describe "#wise_recipient_id" do
    it "is optional" do
      instance = build_instance(wise_recipient_id: nil)
      instance.validate
      expect(instance.errors[:wise_recipient_id]).to be_empty
    end

    it "is required if the wise transfer is marked as sent or deposited" do
      ["sent", "deposited"].each do |aasm_state|
        instance = build_instance(wise_recipient_id: nil, aasm_state:)
        instance.validate

        expect(instance.errors[:wise_recipient_id]).to(
          eq(["can't be blank"]),
          "wise transfer with aasm state #{aasm_state.inspect} should require wise_recipient_id"
        )
      end
    end

    it "must be a UUID-like string" do
      instance = build_instance(wise_recipient_id: "NOPE")
      instance.validate
      expect(instance.errors[:wise_recipient_id]).to eq(["is not a valid Wise recipient ID"])

      instance.wise_recipient_id = "\t3e219880-5f3e-4230-8a5a-9c8c25af26bb "
      instance.validate
      expect(instance.errors[:wise_recipient_id]).to be_empty
      expect(instance.wise_recipient_id).to eq("3e219880-5f3e-4230-8a5a-9c8c25af26bb")
    end

    it "is automatically normalized from a URL" do
      instance = build_instance(wise_recipient_id: "https://wise.com/recipients/3e219880-5f3e-4230-8a5a-9c8c25af26bb?list=ALL")
      instance.validate
      expect(instance.errors[:wise_recipient_id]).to be_empty
      expect(instance.wise_recipient_id).to eq("3e219880-5f3e-4230-8a5a-9c8c25af26bb")
    end
  end

  describe "#recipient_birthday" do
    def birthday_errors(recipient_birthday)
      instance = build_instance(recipient_birthday:)
      instance.validate
      instance.errors[:recipient_birthday]
    end

    it "is required on a new transfer" do
      expect(birthday_errors(nil)).to include("can't be blank")
    end

    it "must be a real date" do
      expect(birthday_errors("13/45/1990")).to include("must be a valid date in MM/DD/YYYY format")
    end

    it "can't be in the future" do
      expect(birthday_errors(1.year.from_now.strftime("%m/%d/%Y"))).to include("can't be in the future")
    end

    it "accepts MM/DD/YYYY and the ISO dates older payout methods hold" do
      expect(birthday_errors("01/15/1990")).to be_empty
      expect(birthday_errors("1990-01-15")).to be_empty
    end

    it "doesn't stop a transfer sent before it was required from being saved" do
      transfer = described_class.create!(
        event: create(:event),
        user: create(:user),
        amount_cents: 100_00,
        currency: "GBP",
        recipient_country: "GB",
        recipient_name: "Fiona Hackworth",
        recipient_email: "fiona@example.com",
        payment_for: "Speaker fee",
        recipient_birthday: "01/15/1990",
        quoted_usd_amount_cents: 130_00 # skips generate_quote!, which needs a live exchange rate
      )
      transfer.recipient_birthday = nil
      transfer.save!(validate: false)

      expect(transfer.reload.update(payment_for: "Speaker fee and travel")).to be(true)
    end
  end

  describe "unsupported recipients" do
    it "rejects new CNY transfers" do
      instance = build_instance(currency: "CNY", account_type: "unionpay")
      instance.validate

      expect(instance.errors[:base]).to eq(["Wise transfers in CNY are currently not supported. Please send an international wire instead."])
    end

    it "lets ops create CNY transfers that were already in flight, which can still be approved" do
      wise_transfer = WiseTransfer.create!(
        event: create(:event),
        user: create(:user),
        amount_cents: 100_00,
        currency: "CNY",
        recipient_country: "CN",
        address_postal_code: "100000",
        recipient_name: "Fiona Hackworth",
        recipient_email: "fiona@example.com",
        payment_for: "Event venue",
        recipient_birthday: "01/15/1990",
        quoted_usd_amount_cents: 14_00, # skips generate_quote!, which needs a live exchange rate
        allow_unsupported_recipient: true
      )

      WiseTransfer.find(wise_transfer.id).mark_approved!
      expect(wise_transfer.reload).to be_approved
    end

    it "suggests a local bank transfer via Wise, then an international wire, for unsupported rails" do
      instance = build_instance(currency: "CAD", account_type: "interac")
      instance.validate

      expect(instance.errors[:base].sole).to end_with("We recommend using a local bank transfer via Wise instead. If that isn't possible, please send an international wire.")
    end
  end

  describe "#mark_failed!" do
    def create_sent_wise_transfer(event:)
      WiseTransfer.create!(
        event:,
        user: create(:user),
        amount_cents: 100_00,
        currency: "GBP",
        recipient_country: "GB",
        recipient_name: "Fiona Hackworth",
        recipient_email: "fiona@example.com",
        payment_for: "Reimbursement for Test Report.",
        recipient_birthday: "01/15/1990",
        # Set so the after_create hook skips generate_quote!, which would
        # otherwise reach for a live exchange rate.
        quoted_usd_amount_cents: 130_00,
        usd_amount_cents: 130_00,
        wise_id: "1234567890",
        wise_recipient_id: "3e219880-5f3e-4230-8a5a-9c8c25af26bb",
        aasm_state: :sent
      )
    end

    it "refuses a sent transfer until ops confirm Wise won't debit us" do
      wise_transfer = create_sent_wise_transfer(event: create(:event))

      expect { wise_transfer.mark_failed!("Beneficiary account is closed") }
        .to raise_error(ArgumentError, /hasn't debited us/)

      expect(wise_transfer.reload).to be_sent
      expect(wise_transfer.canonical_pending_transaction).not_to be_declined
    end

    context "when the transfer pays out a reimbursement report" do
      include ActiveJob::TestHelper

      # Payout holdings live on the reimbursement clearinghouse event, which
      # must exist for their pending transaction to be created.
      let(:clearinghouse) { create(:event, id: EventMappingEngine::EventIds::REIMBURSEMENT_CLEARING) }
      let(:wise_transfer) { create_sent_wise_transfer(event: clearinghouse) }
      let!(:system_user) { create(:user, id: User::SYSTEM_USER_ID) }
      let!(:payout_holding) do
        Reimbursement::PayoutHolding.create!(
          report: create(:reimbursement_report, aasm_state: :reimbursed),
          wise_transfer:,
          amount_cents: 130_00,
          aasm_state: :sent
        )
      end

      it "cancels the report straight away, since no refund will arrive to do it" do
        allow(WiseTransferMailer).to receive(:with).and_call_original
        reversed = []
        allow_any_instance_of(Reimbursement::PayoutHolding).to receive(:reverse!) { |holding| reversed << holding.id }

        expect { wise_transfer.mark_failed!("The recipient's account details were invalid", not_debited: true) }
          .to have_enqueued_mail(ReimbursementMailer, :wise_transfer_failed)
          .with(params: { reimbursement_payout_holding: payout_holding, reason: "The recipient's account details were invalid", cancelled: true, returned: false }, args: [])
          .once

        expect(wise_transfer).to be_failed
        expect(wise_transfer.return_reason).to eq("The recipient's account details were invalid")
        expect(wise_transfer.canonical_pending_transaction.reload).to be_declined
        expect(reversed).to eq([payout_holding.id])
        expect(payout_holding.report.comments.sole.content).to include("cancelled because the transfer failed to send: The recipient's account details were invalid")
        expect(WiseTransferMailer).not_to have_received(:with)
      end

      it "tells the reimbursee the transfer failed to send, not that it was returned" do
        allow_any_instance_of(Reimbursement::PayoutHolding).to receive(:reverse!)

        perform_enqueued_jobs { wise_transfer.mark_failed!("Invalid account", not_debited: true) }

        mail = ActionMailer::Base.deliveries.last
        body = (mail.html_part || mail).body.to_s
        expect(body).to include("failed to send.")
        expect(body).not_to include("was returned")
        expect(body).to include("We've cancelled this reimbursement report")
      end
    end

    context "when the transfer is not a reimbursement payout" do
      let(:wise_transfer) { create_sent_wise_transfer(event: create(:event)) }

      it "returns the funds and notifies the sender instead" do
        allow(ReimbursementMailer).to receive(:with).and_call_original

        expect { wise_transfer.mark_failed!("Beneficiary account is closed", not_debited: true) }
          .to have_enqueued_mail(WiseTransferMailer, :notify_failed)
          .with(params: { wise_transfer:, reason: "Beneficiary account is closed", returned: false }, args: [])
          .once

        expect(wise_transfer).to be_failed
        expect(wise_transfer.canonical_pending_transaction.reload).to be_declined
        expect(ReimbursementMailer).not_to have_received(:with)
      end
    end
  end

  describe "public activity" do
    def create_wise_transfer(aasm_state:)
      WiseTransfer.create!(
        event: create(:event),
        user: create(:user),
        amount_cents: 100_00,
        currency: "GBP",
        recipient_country: "GB",
        recipient_name: "Fiona Hackworth",
        recipient_email: "fiona@example.com",
        payment_for: "Reimbursement for Test Report.",
        recipient_birthday: "01/15/1990",
        # Set so the after_create hook skips generate_quote!, which would
        # otherwise reach for a live exchange rate.
        quoted_usd_amount_cents: 130_00,
        usd_amount_cents: 130_00,
        wise_id: "1234567890",
        wise_recipient_id: "3e219880-5f3e-4230-8a5a-9c8c25af26bb",
        aasm_state:
      )
    end

    it "records an activity when the transfer is rejected" do
      wise_transfer = create_wise_transfer(aasm_state: :pending)

      PublicActivity.with_tracking { wise_transfer.mark_rejected! }

      expect(PublicActivity::Activity.where(trackable: wise_transfer, key: "wise_transfer.rejected")).to exist
    end

    it "records the admin who rejected the transfer as the activity's owner" do
      wise_transfer = create_wise_transfer(aasm_state: :pending)
      admin = create(:user, :make_admin)

      PublicActivity.with_tracking { wise_transfer.mark_rejected!(admin) }

      activity = PublicActivity::Activity.find_by!(trackable: wise_transfer, key: "wise_transfer.rejected")
      expect(activity.owner).to eq(admin)
    end

    it "records a rejection with no actor without an owner, rather than as the sender's" do
      wise_transfer = create_wise_transfer(aasm_state: :pending)

      PublicActivity.with_tracking { wise_transfer.mark_rejected! }

      activity = PublicActivity::Activity.find_by!(trackable: wise_transfer, key: "wise_transfer.rejected")
      expect(activity.owner).to be_nil
    end

    it "records an activity without an owner when the transfer fails" do
      wise_transfer = create_wise_transfer(aasm_state: :sent)

      PublicActivity.with_tracking { wise_transfer.mark_failed!("Beneficiary account is closed", not_debited: true) }

      activity = PublicActivity::Activity.find_by!(trackable: wise_transfer, key: "wise_transfer.failed")
      expect(activity.owner).to be_nil
    end
  end

  describe "ledger" do
    let(:event) { create(:event, :with_positive_balance) }

    def create_transfer
      WiseTransfer.create!(
        event:,
        user: create(:user),
        amount_cents: 100_00,
        currency: "GBP",
        recipient_country: "GB",
        recipient_name: "Recipient",
        recipient_email: "recipient@example.com",
        payment_for: "Speaker fee",
        recipient_birthday: "01/15/1990",
        # Set so the after_create hook skips generate_quote!, which would
        # otherwise reach for a live exchange rate.
        quoted_usd_amount_cents: 130_00,
        usd_amount_cents: 130_00
      )
    end

    it "writes the event's ledger" do
      expect(create_transfer.reload.ledger).to eq(event.ledger)
    end

    # Validation rather than a save, since a payment recipient can't move to
    # another organization.
    it "rewrites the ledger when the event changes" do
      transfer = create_transfer
      new_event = create(:event)

      transfer.event = new_event
      transfer.validate

      expect(transfer.ledger).to eq(new_event.ledger)
    end

    it "is invalid without a ledger" do
      transfer = create_transfer
      transfer.ledger = nil

      expect(transfer).not_to be_valid
      expect(transfer.errors[:ledger]).to include("must exist")
    end
  end
end
