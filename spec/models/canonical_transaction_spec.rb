# frozen_string_literal: true

require "rails_helper"

RSpec.describe CanonicalTransaction, type: :model do
  let(:canonical_transaction) { create(:canonical_transaction) }

  it "is valid" do
    expect(canonical_transaction).to be_valid
  end

  describe "#linked_object_v2" do
    it "finds the ACH transfer a Column reversal pulled funds back for" do
      event = create(:event)
      create(:canonical_pending_transaction, amount_cents: 1000, event:, fronted: true)
      ach_transfer = create(:ach_transfer, event:, column_id: "acht_original", reversal_column_id: "acht_reversal")
      raw_column_transaction = RawColumnTransaction.new(column_transaction: { "transaction_id" => "acht_reversal", "transaction_type" => "ach.outgoing_transfer.settled" })
      canonical_transaction = build(:canonical_transaction, transaction_source: raw_column_transaction)

      expect(canonical_transaction.linked_object_v2).to eq(ach_transfer)
      expect(TransactionEngine::SyntaxSugarService::LinkedObject.new(canonical_transaction:).run).to eq(ach_transfer)
    end
  end

  describe "a card charge" do
    let(:stripe_card) { create(:stripe_card, :with_stripe_id) }
    let(:raw_pending_stripe_transaction) { create(:raw_pending_stripe_transaction, amount_cents: -5_00, date_posted: Date.current, stripe_card:) }
    let!(:cpt) do
      PendingTransactionEngine::CanonicalPendingTransactionService::ImportSingle::Stripe.new(raw_pending_stripe_transaction:).run.tap do |cpt|
        PendingEventMappingEngine::Map::Single::Stripe.new(canonical_pending_transaction: cpt).run
      end
    end

    def import_stripe_transaction(*traits, amount_cents:)
      raw_stripe_transaction = create(:raw_stripe_transaction, *traits, amount_cents:, stripe_card:, stripe_authorization_id: raw_pending_stripe_transaction.stripe_transaction_id)
      hashed_transaction = create(:hashed_transaction, raw_stripe_transaction:)
      TransactionEngine::CanonicalTransactionService::Import::All.new.run
      hashed_transaction.reload.canonical_transaction
    end

    it "settles its authorization in the same database transaction, so the ledger item never counts the charge twice" do
      ledger_item = cpt.ledger_item
      amounts = []
      allow_any_instance_of(Ledger::Item).to receive(:refresh!).and_wrap_original do |m, *args|
        m.call(*args).tap { amounts << m.receiver.amount_cents if m.receiver.id == ledger_item.id }
      end

      ct = import_stripe_transaction(amount_cents: -5_00)

      expect(ct.canonical_pending_transaction).to eq(cpt)
      expect(ct.ledger_item).to eq(ledger_item)
      expect(amounts).to be_present
      expect(amounts).to all(eq(-5_00))
    end

    it "emails the cardholder when it settles for a different amount than was authorized" do
      expect { import_stripe_transaction(amount_cents: -6_00) }.to have_enqueued_mail(CanonicalPendingTransactionMailer, :notify_settled)
    end

    it "leaves a refund alone, since the charge's capture already settled it" do
      capture = import_stripe_transaction(amount_cents: -5_00)
      refund = import_stripe_transaction(:refund, amount_cents: 5_00)

      expect(cpt.reload.canonical_transactions).to contain_exactly(capture)
      expect(refund.canonical_pending_transaction).to be_nil
    end
  end

  describe "#stripe_cardholder" do
    let(:canonical_transaction) { build(:canonical_transaction, transaction_source: raw_stripe_transaction) }

    context "when the cardholder in Stripe's JSON was never synced" do
      let(:stripe_card) { create(:stripe_card, :with_stripe_id) }
      let(:raw_stripe_transaction) do
        create(:raw_stripe_transaction, stripe_card:).tap do |rst|
          rst.update!(stripe_transaction: rst.stripe_transaction.merge("cardholder" => "ich_never_synced"))
        end
      end

      it "returns the card's cardholder" do
        expect(canonical_transaction.stripe_cardholder).to eq(stripe_card.stripe_cardholder)
      end
    end

    context "when we don't have the card" do
      let(:stripe_cardholder) { create(:stripe_cardholder) }
      let(:raw_stripe_transaction) do
        create(:raw_stripe_transaction).tap do |rst|
          rst.update!(stripe_transaction: rst.stripe_transaction.merge("card" => "ic_unknown", "cardholder" => stripe_cardholder.stripe_id))
        end
      end

      it "falls back to the cardholder in Stripe's JSON" do
        expect(canonical_transaction.stripe_card).to be_nil
        expect(canonical_transaction.stripe_cardholder).to eq(stripe_cardholder)
      end
    end
  end

  describe "friendly_memo" do
    it "does not permit empty string" do
      canonical_transaction.friendly_memo = ""
      expect(canonical_transaction).to_not be_valid

      canonical_transaction.friendly_memo = " "
      expect(canonical_transaction).to_not be_valid

      canonical_transaction.friendly_memo = "Friendly Memo"
      expect(canonical_transaction).to be_valid
    end

    it "does permit nil" do
      canonical_transaction.friendly_memo = nil
      expect(canonical_transaction).to be_valid
    end
  end

  describe "custom_memo" do
    it "treats empty strings as nil" do
      canonical_transaction.custom_memo = ""
      expect(canonical_transaction).to be_valid
      expect(canonical_transaction.custom_memo).to be_nil

      canonical_transaction.custom_memo = " "
      expect(canonical_transaction).to be_valid
      expect(canonical_transaction.custom_memo).to be_nil

      canonical_transaction.custom_memo = "Custom Memo"
      expect(canonical_transaction).to be_valid
    end

    it "removes whitespace from strings" do
      canonical_transaction.custom_memo = " Custom Memo"
      expect(canonical_transaction).to be_valid
      expect(canonical_transaction.custom_memo).to eql("Custom Memo")
    end

    it "does permit nil" do
      canonical_transaction.custom_memo = nil
      expect(canonical_transaction).to be_valid
    end
  end

  describe "#search_memo" do
    context "when the memo is a partial match for the search query" do
      it "still finds the transaction" do
        canonical_transaction = create(:canonical_transaction, memo: "POSTAGE GOSHIPPO.COM")
        expect(CanonicalTransaction.search_memo("go shippo")).to contain_exactly(canonical_transaction)
      end
    end
  end

  describe "hcb_code" do
    it "is reachable from the canonical transaction and is created eagerly" do
      canonical_transaction = create(:canonical_transaction)
      expect { canonical_transaction.local_hcb_code }.to_not change(HcbCode, :count)
      expect(canonical_transaction.local_hcb_code).to be_present
    end
  end

  describe "#likely_card_transaction_refund?" do
    let(:card_charge_hcb_code) { instance_double(HcbCode, card_charge?: true) }
    let(:other_hcb_code) { instance_double(HcbCode, card_charge?: false) }

    def build_ct(source_type:, amount_cents:, hcb_code:)
      ct = build(:canonical_transaction, amount_cents:)
      ct.transaction_source_type = source_type
      allow(ct).to receive(:local_hcb_code).and_return(hcb_code)
      ct
    end

    it "is true for a positive Stripe transaction" do
      expect(build_ct(source_type: RawStripeTransaction.name, amount_cents: 100, hcb_code: card_charge_hcb_code)).to be_likely_card_transaction_refund
    end

    it "is true for a dispute payout from Column mapped to a card charge" do
      expect(build_ct(source_type: RawColumnTransaction.name, amount_cents: 100, hcb_code: card_charge_hcb_code)).to be_likely_card_transaction_refund
    end

    it "is false for a Column transaction not mapped to a card charge" do
      expect(build_ct(source_type: RawColumnTransaction.name, amount_cents: 100, hcb_code: other_hcb_code)).not_to be_likely_card_transaction_refund
    end

    it "is false for a negative Column transaction mapped to a card charge" do
      expect(build_ct(source_type: RawColumnTransaction.name, amount_cents: -100, hcb_code: card_charge_hcb_code)).not_to be_likely_card_transaction_refund
    end
  end
end
