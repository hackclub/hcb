# frozen_string_literal: true

require "rails_helper"

RSpec.describe AchTransfer, type: :model do
  let_it_be(:event) {
    event = create(:event)
    create(:canonical_pending_transaction, amount_cents: 1000, event:, fronted: true)
    event
  }
  let_it_be(:ach_transfer) { create(:ach_transfer, event:) }

  context "when created without a payment recipient" do
    it "creates one" do
      expect(ach_transfer.payment_recipient).not_to be_nil

      expect(ach_transfer).to be_valid
    end

    it "copies over payment details" do
      expect(ach_transfer.payment_recipient.name).to           eq(ach_transfer.recipient_name)
      expect(ach_transfer.payment_recipient.account_number).to eq(ach_transfer.account_number)
      expect(ach_transfer.payment_recipient.routing_number).to eq(ach_transfer.routing_number)
      expect(ach_transfer.payment_recipient.bank_name).to      eq(ach_transfer.bank_name)

      expect(ach_transfer).to be_valid
    end
  end

  context "when created with a payment recipient" do
    it "copies over payment details to transfer when none provided" do
      recipient = create(:payment_recipient, event:)
      expect {
        ach_transfer = create(:ach_transfer, :without_payment_details, payment_recipient: recipient, event:)

        expect(recipient.name).to           eq(ach_transfer.recipient_name)
        expect(recipient.account_number).to eq(ach_transfer.account_number)
        expect(recipient.routing_number).to eq(ach_transfer.routing_number)
        expect(recipient.bank_name).to      eq(ach_transfer.bank_name)
      }.not_to change(recipient, :account_number)
    end

    it "updates payment recipient when details change" do
      recipient = create(:payment_recipient, event:)
      original_account_number = recipient.account_number
      new_account_number = Faker::Bank.account_number
      expect {
        ach_transfer = create(:ach_transfer, account_number: new_account_number, payment_recipient: recipient, event:)
        recipient.reload

        expect(recipient.name).to           eq(ach_transfer.recipient_name)
        expect(recipient.account_number).to eq(ach_transfer.account_number)
        expect(recipient.routing_number).to eq(ach_transfer.routing_number)
        expect(recipient.bank_name).to      eq(ach_transfer.bank_name)
      }.to change(recipient, :account_number).from(original_account_number).to(new_account_number)
    end
  end

  describe "payment_for validation" do
    it "allows a payment_for of 255 characters" do
      ach_transfer = build(:ach_transfer, event:, payment_for: "a" * 255)

      expect(ach_transfer).to be_valid
    end

    it "rejects a payment_for longer than 255 characters" do
      ach_transfer = build(:ach_transfer, event:, payment_for: "a" * 256)

      expect(ach_transfer).not_to be_valid
      expect(ach_transfer.errors[:payment_for]).to include("is too long (maximum is 255 characters)")
    end

    it "rejects a payment_for that is changed to be longer than 255 characters" do
      expect(ach_transfer.update(payment_for: "a" * 256)).to be false

      expect(ach_transfer.errors[:payment_for]).to include("is too long (maximum is 255 characters)")
      expect(ach_transfer.reload.payment_for).to be_nil
    end

    it "allows saving an existing record whose payment_for is already too long" do
      ach_transfer.update_column(:payment_for, "a" * 256)

      expect(ach_transfer.reload.update(recipient_name: "Fiona Hackworth")).to be true
    end

    it "allows transitioning an existing record whose payment_for is already too long" do
      ach_transfer.update_column(:payment_for, "a" * 256)

      expect { ach_transfer.reload.mark_rejected! }.to change(ach_transfer, :aasm_state).to("rejected")
    end
  end

  describe "rejecting and canceling" do
    def activity = PublicActivity::Activity.where(trackable: ach_transfer).sole

    it "credits a rejection to the staff member who processed it" do
      admin = create(:user, :make_admin)

      PublicActivity.with_tracking { ach_transfer.mark_rejected!(admin) }

      expect(ach_transfer.processor).to eq(admin)
      expect(activity).to have_attributes(key: "ach_transfer.rejected", owner: admin)
    end

    it "logs a cancellation under whoever canceled it, without making them its processor" do
      canceler = create(:user)

      PublicActivity.with_tracking { ach_transfer.cancel!(canceler) }

      expect(ach_transfer).to be_rejected
      expect(ach_transfer.processor).to be_nil
      expect(activity).to have_attributes(key: "ach_transfer.canceled", owner: canceler)
    end
  end

  describe ".truncate_payment_for" do
    it "shortens text that exceeds the limit" do
      truncated = described_class.truncate_payment_for("a" * 5_000)

      expect(truncated.length).to eq(255)
    end

    it "produces text that satisfies the payment_for validation" do
      ach_transfer = build(:ach_transfer, event:, payment_for: described_class.truncate_payment_for("a" * 5_000))
      ach_transfer.validate

      expect(ach_transfer.errors[:payment_for]).to be_empty
    end

    it "leaves text within the limit untouched" do
      expect(described_class.truncate_payment_for("Shipment of potions")).to eq("Shipment of potions")
    end

    it "accepts nil" do
      expect(described_class.truncate_payment_for(nil)).to be_nil
    end
  end

  describe "#send_ach_transfer!" do
    before do
      allow(ColumnService).to receive(:post).with(/\/account-numbers\z/, anything).and_return(
        { "id" => "acno_1234", "account_number" => "1234", "routing_number" => "1234", "bic" => "1234" }
      )
      allow(ColumnService).to receive(:post).with("/transfers/ach", anything).and_return({ "id" => "acht_1234" })
    end

    # Records predating the length validation are exempt from it, so the
    # description has to be trimmed here too or Column rejects the transfer.
    it "truncates an existing over-long payment_for before sending it to Column" do
      ach_transfer.update_column(:payment_for, "a" * 300)

      ach_transfer.reload.send_ach_transfer!

      expect(ColumnService).to have_received(:post).with(
        "/transfers/ach", hash_including(description: AchTransfer.truncate_payment_for("a" * 300))
      )
    end
  end

  describe "#reverse!" do
    # Funded first, as when the transfer was sent; both shared and refound.
    before_all { create(:canonical_pending_transaction, amount_cents: 1000, event:, fronted: true) }
    let_it_be(:ach_transfer) { create(:ach_transfer, event:, column_id: "acht_original", aasm_state: :deposited) }

    before do
      allow(ColumnService).to receive(:post).with("/transfers/ach/acht_original/reverse", anything).and_return({ "id" => "acht_reversal" })
    end

    it "sends the reversal to Column, keeps its id and records who asked" do
      admin = create(:user, :make_admin)

      PublicActivity.with_tracking do
        ach_transfer.reverse!("duplicated_entry", processed_by: admin)
      end

      expect(ColumnService).to have_received(:post).with(
        "/transfers/ach/acht_original/reverse",
        { reason: "duplicated_entry", idempotency_key: "reverse_#{ach_transfer.id}" }
      )
      expect(ach_transfer.reload.reversal_column_id).to eq("acht_reversal")
      expect(ach_transfer).to be_deposited
      expect(ach_transfer).not_to be_may_reverse

      activity = PublicActivity::Activity.find_by!(trackable: ach_transfer, key: "ach_transfer.reversed")
      expect(activity.owner).to eq(admin)
      expect(activity.parameters[:reason]).to eq("duplicated_entry")
    end

    it "passes an optional description, trimmed to what Column accepts" do
      ach_transfer.reverse!("incorrect_amount", description: "a" * 300)

      expect(ColumnService).to have_received(:post).with(
        "/transfers/ach/acht_original/reverse",
        hash_including(description: AchTransfer.truncate_payment_for("a" * 300))
      )
    end

    it "only reverses a deposited transfer, once" do
      ach_transfer.update!(aasm_state: :in_transit)
      expect { ach_transfer.reverse!("incorrect_amount") }.to raise_error(ArgumentError, /deposited/)

      ach_transfer.update!(aasm_state: :deposited, reversal_column_id: "acht_reversal")
      expect { ach_transfer.reverse!("incorrect_amount") }.to raise_error(ArgumentError, /deposited/)

      expect(ColumnService).not_to have_received(:post)
    end

    it "refuses a reason Column does not list" do
      expect { ach_transfer.reverse!("felt_like_it") }.to raise_error(ArgumentError, /unknown reversal reason/)
      expect(ColumnService).not_to have_received(:post)
    end

    it "has no reversals for realtime transfers" do
      ach_transfer.update!(column_id: "rttr_1234")

      expect(ach_transfer).not_to be_may_reverse
    end
  end

  describe "public activity" do
    it "attributes creation to the transfer creator when no controller is present" do
      creator = create(:user)

      transfer = PublicActivity.with_tracking do
        create(:ach_transfer, event:, creator:)
      end

      activity = PublicActivity::Activity.find_by!(trackable: transfer, key: "ach_transfer.create")
      expect(activity.owner).to eq(creator)
    end

    describe "when the transfer is deposited" do
      let(:transfer) { create(:ach_transfer, event:, creator: create(:user), aasm_state: :in_transit) }

      it "logs a deposited activity with no owner on the organization's feed" do
        PublicActivity.with_tracking { transfer.mark_deposited! }

        activity = PublicActivity::Activity.find_by!(trackable: transfer, key: "ach_transfer.deposited")
        expect(activity.owner).to be_nil
        expect(activity.event_id).to eq(event.id)
      end

      it "logs only once when a resent transfer is deposited again" do
        PublicActivity.with_tracking do
          transfer.mark_deposited!
          transfer.mark_in_transit!
          transfer.mark_deposited!
        end

        expect(PublicActivity::Activity.where(trackable: transfer, key: "ach_transfer.deposited").count).to eq(1)
      end
    end
  end

  describe "invoiced_at validation" do
    it "allows invoiced_at to be nil" do
      ach_transfer = build(:ach_transfer, event:, invoiced_at: nil)
      expect(ach_transfer).to be_valid
    end

    it "allows invoiced_at to be on the same day as creation" do
      ach_transfer = build(:ach_transfer, event:, invoiced_at: Date.current)
      expect(ach_transfer).to be_valid
    end

    it "allows invoiced_at to be before the creation date" do
      ach_transfer = build(:ach_transfer, event:, invoiced_at: 1.day.ago.to_date)
      expect(ach_transfer).to be_valid
    end

    it "rejects invoiced_at when it's after the creation date" do
      future_date = 1.day.from_now.to_date
      ach_transfer = build(:ach_transfer, event:, invoiced_at: future_date)

      expect(ach_transfer).not_to be_valid
      expect(ach_transfer.errors[:invoiced_at]).to include("cannot be after the transfer creation date")
    end
  end
  describe "scheduled transfers" do
    let_it_be(:event) { create(:event, :with_positive_balance) }
    let(:scheduled_transfer) { create(:ach_transfer, event:, scheduled_on: 1.week.from_now.to_date) }

    def import_pending_transaction(ach_transfer)
      # What AchTransfer::DailyJob's send, then the nightly import, do once the
      # scheduled day arrives.
      rpoat = PendingTransactionEngine::RawPendingOutgoingAchTransactionService::OutgoingAch::ImportSingle.new(ach_transfer:).run
      PendingTransactionEngine::CanonicalPendingTransactionService::ImportSingle::OutgoingAch.new(raw_pending_outgoing_ach_transaction: rpoat).run
    end

    it "eagerly create an intended ledger item instead of a pending transaction" do
      expect(scheduled_transfer.canonical_pending_transaction).to be_nil

      item = scheduled_transfer.ledger_item
      expect(item).to be_present
      expect(item.status).to eq("intended")
      expect(item.amount_cents).to eq(0)
      expect(item.memo).to eq("ACH to #{scheduled_transfer.recipient_name}")
      expect(item.hcb_code).to eq(scheduled_transfer.local_hcb_code)
      expect(item.author).to eq(scheduled_transfer.creator)
      # intended_at captures the creation time and is preserved through refresh!.
      expect(item.intended_at).to be_within(1.second).of(scheduled_transfer.created_at)
      expect(item.datetime).to be_within(1.second).of(scheduled_transfer.created_at)
      # Mapped to the event's ledger via the linked object, even without a CPT.
      expect(item.primary_ledger).to eq(event.ledger)
    end

    it "reuse the intended item when the pending transaction is imported after sending" do
      item = scheduled_transfer.ledger_item

      cpt = import_pending_transaction(scheduled_transfer)

      expect(cpt.reload.ledger_item).to eq(item)
      expect(Ledger::Item.where(linked_object: scheduled_transfer).count).to eq(1)
      item.reload
      expect(item.status).to eq("pending")
      expect(item.amount_cents).to eq(-scheduled_transfer.amount)
      expect(item.intended_at).to be_nil
    end

    it "show the intended item as rejected when canceled before being sent" do
      item = scheduled_transfer.ledger_item

      scheduled_transfer.mark_rejected!

      expect(item.reload.status).to eq("rejected")
    end

    it "don't apply to a transfer sent right away, whose pending transaction creates the item" do
      transfer = create(:ach_transfer, event:)

      expect(transfer.canonical_pending_transaction).to be_present
      expect(transfer.reload.ledger_item).to eq(transfer.canonical_pending_transaction.ledger_item)
      expect(Ledger::Item.where(linked_object: transfer).count).to eq(1)
    end
  end

  describe "ledger" do
    let_it_be(:event) { create(:event, :with_positive_balance) }

    def create_transfer
      create(:ach_transfer, event:)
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

  describe "lifecycle timestamps" do
    before do
      allow(ColumnService).to receive(:post) do |url, _params|
        # Also answers the account number that sending the transfer creates.
        { "id" => url == "/transfers/ach" ? "acht_1234" : "acno_1234", "account_number" => "1234", "routing_number" => "1234", "bic" => "1234" }
      end
    end

    let(:admin) { create(:user, :make_admin) { |user| create(:governance_admin_transfer_limit, user:) } }
    let(:transfer) { create(:ach_transfer, event:) }

    it "records approval, sending and settling" do
      freeze_time
      approved_at = Time.current
      transfer.approve!(admin)

      travel 1.day
      transfer.mark_deposited!

      expect(transfer.reload).to have_attributes(
        approved_at:, in_transit_at: approved_at, deposited_at: Time.current,
        scheduled_at: nil, resent_at: nil, failed_at: nil, returned_at: nil, canceled_at: nil
      )
    end

    it "keeps the approval time of a scheduled transfer once a job sends it" do
      freeze_time
      approved_at = Time.current
      transfer = create(:ach_transfer, event:, scheduled_on: 1.day.from_now)
      transfer.approve!(admin)
      expect(transfer.reload).to have_attributes(approved_at:, scheduled_at: approved_at, in_transit_at: nil)

      travel 2.days
      AchTransfer::DailyJob.perform_now

      expect(transfer.reload).to have_attributes(approved_at:, in_transit_at: Time.current)
    end

    it "records a resend without changing the approval or first deposit" do
      freeze_time
      approved_at = Time.current
      transfer.approve!(admin)
      transfer.mark_deposited!

      travel 1.day
      transfer.mark_in_transit!

      expect(transfer.reload).to have_attributes(approved_at:, deposited_at: approved_at, in_transit_at: Time.current, resent_at: Time.current)
    end

    it "records a rejection" do
      transfer.mark_rejected!(admin)

      expect(transfer.reload).to have_attributes(rejected_at: be_present, canceled_at: nil, canceled_by: nil)
    end

    it "records who canceled it" do
      canceler = create(:user)
      transfer.cancel!(canceler)

      expect(transfer.reload).to have_attributes(canceled_at: be_present, canceled_by: canceler)
    end

    it "records a rejection after approval as a cancellation by nobody" do
      transfer.mark_scheduled!
      transfer.mark_rejected!(admin)

      expect(transfer.reload).to have_attributes(canceled_at: be_present, canceled_by: nil)
    end

    it "records who canceled it after approval" do
      canceler = create(:user)
      transfer.mark_scheduled!
      transfer.cancel!(canceler)

      expect(transfer.reload).to have_attributes(canceled_at: be_present, canceled_by: canceler)
    end

    it "records a transfer the bank canceled before sending as failed, not returned" do
      transfer.mark_in_transit!
      transfer.mark_failed!(reason: "Transfer canceled by sender", returned: false)

      expect(transfer.reload).to have_attributes(failed_at: be_present, returned_at: nil, return_reason: "Transfer canceled by sender")
    end

    it "records a return, with its reason" do
      transfer.mark_in_transit!
      transfer.mark_failed!(reason: "No Account", returned: true)

      expect(transfer.reload).to have_attributes(failed_at: be_present, returned_at: be_present, return_reason: "No Account")
    end

    it "treats any failure after the deposit as a return" do
      transfer.mark_in_transit!
      transfer.mark_deposited!
      transfer.mark_failed!

      expect(transfer.reload.returned_at).to be_present
    end
  end
end
