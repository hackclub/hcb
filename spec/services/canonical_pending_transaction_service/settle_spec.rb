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

  # A transaction that arrives before it is matched to its pending transaction
  # gets a ledger item of its own (CanonicalTransaction#assign_ledger_item).
  context "when the canonical transaction is on a ledger item of its own" do
    let!(:canonical_pending_transaction) { create(:canonical_pending_transaction, amount_cents: -500) }
    let!(:canonical_transaction) { create(:canonical_transaction, amount_cents: -500) }
    let(:pending_item) { canonical_pending_transaction.reload.ledger_item }
    let(:own_item) { canonical_transaction.reload.ledger_item }

    it "merges that item into the pending transaction's item rather than leaving it empty" do
      comment = create(:comment, commentable: own_item)

      service.run!

      expect(canonical_transaction.reload.ledger_item).to eq(pending_item)
      expect(Ledger::Item.exists?(own_item.id)).to be(false)
      expect(comment.reload.commentable).to eq(pending_item)
    end

    it "moves only the canonical transaction when its item holds other transactions" do
      other_ct = create(:canonical_transaction, amount_cents: -100, ledger_item_id: own_item.id)

      service.run!

      expect(canonical_transaction.reload.ledger_item).to eq(pending_item)
      expect(own_item.reload.canonical_transactions).to contain_exactly(other_ct)
    end

    it "moves only the canonical transaction when something else still references its item" do
      Admin::LedgerAudit::Task.create!(ledger_item: own_item)
      allow(Rails.error).to receive(:report)

      service.run!

      expect(canonical_transaction.reload.ledger_item).to eq(pending_item)
      expect(Ledger::Item.exists?(own_item.id)).to be(true)
      expect(Rails.error).to have_received(:report).with(instance_of(ActiveRecord::InvalidForeignKey), anything)
    end
  end

  # RawColumnTransaction#canonize creates the canonical transaction and settles
  # it in one database transaction, so the item the canonical transaction is
  # given on commit is the one the settle mapping moves it off.
  it "leaves no empty ledger item when the canonical transaction is created and settled together" do
    canonical_pending_transaction = create(:canonical_pending_transaction, amount_cents: -500)
    canonical_transaction = nil

    expect {
      ActiveRecord::Base.transaction do
        canonical_transaction = create(:canonical_transaction, amount_cents: -500)
        described_class.new(canonical_transaction:, canonical_pending_transaction:).run!
      end
    }.not_to change(Ledger::Item, :count)

    expect(canonical_transaction.reload.ledger_item).to eq(canonical_pending_transaction.reload.ledger_item)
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
