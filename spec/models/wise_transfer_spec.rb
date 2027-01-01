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

    it "accepts MM/DD/YYYY but not ISO dates" do
      expect(birthday_errors("01/15/1990")).to be_empty
      expect(birthday_errors("1990-01-15")).to include("must be a valid date in MM/DD/YYYY format")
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

    context "when the transfer pays out a reimbursement report" do
      # Payout holdings live on the reimbursement clearinghouse event, which
      # must exist for their pending transaction to be created.
      let_it_be(:clearinghouse) { create(:event, id: EventMappingEngine::EventIds::REIMBURSEMENT_CLEARING) }
      let(:wise_transfer) { create_sent_wise_transfer(event: clearinghouse) }
      let!(:payout_holding) do
        Reimbursement::PayoutHolding.create!(
          report: create(:reimbursement_report),
          wise_transfer:,
          amount_cents: 130_00,
          aasm_state: :sent
        )
      end

      it "fails the payout holding so the report can be reversed, and notifies the reimbursee" do
        allow(WiseTransferMailer).to receive(:with).and_call_original

        expect { wise_transfer.mark_failed!("The recipient's account details were invalid") }
          .to have_enqueued_mail(ReimbursementMailer, :wise_transfer_failed)
          .with(params: { reimbursement_payout_holding: payout_holding, reason: "The recipient's account details were invalid" }, args: [])
          .once

        expect(wise_transfer).to be_failed
        expect(wise_transfer.return_reason).to eq("The recipient's account details were invalid")
        expect(wise_transfer.canonical_pending_transaction.reload).to be_declined
        expect(payout_holding.reload).to be_failed
        expect(payout_holding).to be_may_mark_reversed
        expect(WiseTransferMailer).not_to have_received(:with)
      end
    end

    context "when the transfer is not a reimbursement payout" do
      let(:wise_transfer) { create_sent_wise_transfer(event: create(:event)) }

      it "notifies the sender instead" do
        allow(ReimbursementMailer).to receive(:with).and_call_original

        expect { wise_transfer.mark_failed!("Beneficiary account is closed") }
          .to have_enqueued_mail(WiseTransferMailer, :notify_failed)
          .with(params: { wise_transfer:, reason: "Beneficiary account is closed" }, args: [])
          .once

        expect(wise_transfer).to be_failed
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

    it "records an activity without an owner when the transfer fails" do
      wise_transfer = create_wise_transfer(aasm_state: :sent)

      PublicActivity.with_tracking { wise_transfer.mark_failed!("Beneficiary account is closed") }

      activity = PublicActivity::Activity.find_by!(trackable: wise_transfer, key: "wise_transfer.failed")
      expect(activity.owner).to be_nil
    end
  end

  describe "ledger" do
    let_it_be(:event) { create(:event, :with_positive_balance) }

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

  describe "transaction category" do
    let(:event) { create(:event, :with_positive_balance) }

    def create_transfer(**attrs)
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
        usd_amount_cents: 130_00,
        **attrs
      )
    end

    it "gives its pending transaction the chosen category" do
      transfer = create_transfer(transaction_category_slug: "venue")

      expect(transfer.canonical_pending_transaction.category_mapping).to have_attributes(assignment_strategy: "manual", category: have_attributes(slug: "venue"))
    end

    it "leaves its pending transaction uncategorized when none was chosen" do
      transfer = create_transfer(transaction_category_slug: "")

      expect(transfer.transaction_category_slug).to be_nil
      expect(transfer.canonical_pending_transaction.category_mapping).to be_nil
    end

    it "only takes a category an organizer can pick" do
      expect { create_transfer(transaction_category_slug: "internal-transfer") }.to raise_error(ActiveRecord::RecordInvalid, /Transaction category slug/)
    end
  end
end
