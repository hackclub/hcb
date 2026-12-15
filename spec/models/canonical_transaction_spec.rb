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
  describe "settling a card charge on import" do
    let(:stripe_card) { create(:stripe_card, :with_stripe_id) }
    let(:rpst) do
      create(:raw_pending_stripe_transaction, amount_cents: -1924, date_posted: Date.current).tap do |rpst|
        rpst.update!(stripe_transaction: rpst.stripe_transaction.merge("card" => { "id" => stripe_card.stripe_id }))
      end
    end
    let(:cpt) do
      PendingTransactionEngine::CanonicalPendingTransactionService::ImportSingle::Stripe.new(raw_pending_stripe_transaction: rpst).run
      rpst.reload.canonical_pending_transaction
    end

    def import_settled(*traits, amount_cents: -1924)
      create(:raw_stripe_transaction, *traits, stripe_card:, amount_cents:, stripe_authorization_id: rpst.stripe_transaction_id, date_posted: Date.current)
      TransactionEngine::HashedTransactionService::RawStripeTransaction::Import.new.run
      TransactionEngine::CanonicalTransactionService::Import::All.new.run
    end

    it "settles the pending transaction right away so the charge isn't counted twice" do
      cpt
      import_settled

      expect(cpt.reload).to be_settled
      expect(cpt.ledger_item.reload).to have_attributes(amount_cents: -1924, status: "settled")
    end

    it "doesn't settle the charge a second time when it's refunded" do
      cpt
      import_settled
      import_settled(:refund, amount_cents: 1924)

      expect(cpt.canonical_pending_settled_mappings.count).to eq(1)
      expect(cpt.ledger_item.reload.amount_cents).to eq(0)
    end

    it "still imports a transaction whose authorization has no pending transaction yet" do
      rpst

      expect { import_settled }.to change(CanonicalTransaction, :count).by(1)
    end
  end
end
