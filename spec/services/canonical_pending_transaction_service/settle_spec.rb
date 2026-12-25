# frozen_string_literal: true

require "rails_helper"

RSpec.describe CanonicalPendingTransactionService::Settle do
  let_it_be(:canonical_pending_transaction) { create(:canonical_pending_transaction) }
  let_it_be(:canonical_transaction) { create(:canonical_transaction) }

  let(:service) {
    CanonicalPendingTransactionService::Settle.new(
      canonical_transaction:,
      canonical_pending_transaction:
    )
  }

  it "creates a canonical_pending_settled_mapping" do
    service.run!

    canonical_transaction.reload
    canonical_pending_transaction.reload

    canonical_pending_settled_mapping = CanonicalPendingSettledMapping.last
    expect(canonical_transaction.canonical_pending_settled_mapping).to eq(canonical_pending_settled_mapping)
    expect(canonical_pending_transaction.canonical_pending_settled_mappings).to eq([canonical_pending_settled_mapping])
  end

  context "when canonical_pending_transaction has a custom_memo" do
    let(:canonical_pending_transaction) { create(:canonical_pending_transaction, custom_memo: "I am a custom memo") }

    context "when canonical_transaction custom_memo is nil" do
      let(:canonical_transaction) { create(:canonical_transaction, custom_memo: nil) }

      it "should copy the custom_memo from the pending transaction" do
        service.run!

        expect(canonical_transaction.reload.custom_memo).to eq(canonical_pending_transaction.custom_memo)
      end
    end

    context "when canonical_transaction has a custom_memo" do
      let(:canonical_transaction) { create(:canonical_transaction, custom_memo: "I am a different custom memo") }

      it "should keep the canonical_transaction's custom_memo" do
        initial_custom_memo = canonical_transaction.custom_memo

        service.run!

        expect(canonical_transaction.reload.custom_memo).to eq(initial_custom_memo)
        expect(canonical_transaction.custom_memo).to_not eq(canonical_pending_transaction.custom_memo)
      end
    end
  end

  context "when the cardholder has a spending control" do
    let(:event) { create(:event) }
    let(:user) { create(:user) }
    let!(:control) { create(:organizer_position, event:, user:, role: :member).spending_controls.create! }
    let(:stripe_card) { create(:stripe_card, :with_stripe_id, event:, stripe_cardholder: create(:stripe_cardholder, user:)) }
    let(:canonical_pending_transaction) do
      create(:canonical_pending_transaction, amount_cents: -10_00, raw_pending_stripe_transaction: create(:raw_pending_stripe_transaction, stripe_card:))
    end
    let(:canonical_transaction) { create(:canonical_transaction, amount_cents: -12_50, transaction_source: create(:raw_stripe_transaction, stripe_card:)) }

    it "checks the balance with the amount captured beyond the hold" do
      expect(canonical_pending_transaction.ledger_item_id).to be_present
      expect(SpendingControlService).to receive(:check_low_balance)
        .with(control, ledger_item_id: canonical_pending_transaction.ledger_item_id, balance_change_cents: -2_50)

      service.run!
    end

    it "checks the balance with the whole amount of a later capture, whose hold is already gone" do
      create(:canonical_pending_settled_mapping, canonical_pending_transaction:,
                                                 canonical_transaction: create(:canonical_transaction, amount_cents: -10_00, transaction_source: create(:raw_stripe_transaction, stripe_card:)))
      expect(SpendingControlService).to receive(:check_low_balance)
        .with(control, ledger_item_id: canonical_pending_transaction.ledger_item_id, balance_change_cents: -12_50)

      service.run!
    end

    context "when the settled transaction is a refund" do
      let(:canonical_transaction) { create(:canonical_transaction, amount_cents: 12_50, transaction_source: create(:raw_stripe_transaction, :refund, stripe_card:)) }

      it "does not check the balance" do
        expect(SpendingControlService).not_to receive(:check_low_balance)

        service.run!
      end
    end
  end

  context "when the canonical pending transaction has a transaction category" do
    let(:canonical_pending_transaction) do
      cpt = create(:canonical_pending_transaction, category_slug: "rent")
      cpt.category_mapping.update(assignment_strategy: "manual")
      cpt
    end

    context "when the canonical transaction does not have one" do
      let(:canonical_transaction) { create(:canonical_transaction, category_slug: nil) }

      it "assigns the same category and assignment strategy to the canonical transaction" do
        service.run!

        canonical_transaction.reload
        expect(canonical_transaction.category.slug).to eq("rent")
        expect(canonical_transaction.category_mapping.assignment_strategy).to eq("manual")
      end
    end

    context "when the canonical transaction has a transaction category" do
      let(:canonical_transaction) { create(:canonical_transaction, category_slug: "server-hosting") }

      it "keeps the canonical transactions' category" do
        service.run!

        expect(canonical_transaction.reload.category.slug).to eq("server-hosting")
      end
    end
  end
end
