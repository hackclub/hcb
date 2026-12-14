# frozen_string_literal: true

require "rails_helper"

describe PendingTransactionEngine::CanonicalPendingTransactionService::ImportSingle::Invoice do

  context "when passing a raw pending invoice transaction that is not yet processed" do
    it "processes into a CanonicalPendingTransaction" do
      raw_pending_invoice_transaction = create(:raw_pending_invoice_transaction, date_posted: Date.current)

      expect do
        described_class.new(raw_pending_invoice_transaction:).run
      end.to change { CanonicalPendingTransaction.count }.by(1)
    end
  end

  context "when passing a raw pending invoice transaction that is already processed" do
    let(:raw_pending_invoice_transaction) { create(:raw_pending_invoice_transaction) }

    before do
      _processed_invoice_canonical_pending_transaction = create(:canonical_pending_transaction, raw_pending_invoice_transaction:)
    end

    it "ignores it when processing" do
      expect do
        described_class.new(raw_pending_invoice_transaction:).run
      end.to change { CanonicalPendingTransaction.count }.by(0)
    end
  end

  context "attributes" do
    let(:raw_pending_invoice_transaction) { create(:raw_pending_invoice_transaction, date_posted: Date.current, amount_cents: 42) }

    before do
      raw_pending_invoice_transaction
    end

    context "when processed" do
      it "copies the attributes and sets fronted to true" do
        expect do
          described_class.new(raw_pending_invoice_transaction:).run
        end.to change { CanonicalPendingTransaction.count }.by(1)

        canonical_pending_transaction = CanonicalPendingTransaction.last
        expect(canonical_pending_transaction.date).to eq(raw_pending_invoice_transaction.date_posted)
        expect(canonical_pending_transaction.memo).to eq(raw_pending_invoice_transaction.memo)
        expect(canonical_pending_transaction.amount_cents).to eq(raw_pending_invoice_transaction.amount_cents)
        expect(canonical_pending_transaction.fronted).to eq(true)
        expect(canonical_pending_transaction.category.slug).to eq("donations")
        expect(canonical_pending_transaction.category_mapping.assignment_strategy).to eq("automatic")
      end
    end
  end

  context "when the invoice repays a personal transaction" do
    include_context "card locking charges"

    let(:charge) { create_settled_card_charge(user:, settled_at: 3.days.ago) }
    let(:invoice) { create(:invoice) }
    let(:raw_pending_invoice_transaction) { create(:raw_pending_invoice_transaction, invoice_transaction_id: invoice.id, date_posted: Date.current) }

    before do
      allow_any_instance_of(Sponsor).to receive(:create_stripe_customer).and_return(true)
      PersonalTransaction.create!(ledger_item: charge, reporter: user, invoice:)
    end

    it "gives the pending transaction the repaid charge's category and waives the fee" do
      TransactionCategoryService.new(model: charge.canonical_transactions.sole).set!(slug: "food-fun", assignment_strategy: "manual")

      cpt = described_class.new(raw_pending_invoice_transaction:).run

      expect(cpt.category.slug).to eq("food-fun")
      expect(cpt.category_mapping.assignment_strategy).to eq("automatic")
      expect(cpt.fee_waived).to eq(true)
    end

    it "leaves the pending transaction uncategorized when the repaid charge is" do
      cpt = described_class.new(raw_pending_invoice_transaction:).run

      expect(cpt.category).to be_nil
    end
  end
end
