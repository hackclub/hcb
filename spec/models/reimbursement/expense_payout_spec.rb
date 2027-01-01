# frozen_string_literal: true

require "rails_helper"

RSpec.describe Reimbursement::ExpensePayout, type: :model do
  let_it_be(:event) { create(:event) }
  let_it_be(:report) { create(:reimbursement_report, event:) }

  def payout_for(expense)
    expense.update_column(:aasm_state, "approved")
    report.update_column(:aasm_state, "reimbursement_approved")

    described_class.create!(amount_cents: -expense.amount_cents, event:, expense:)
  end

  describe "#reverse!" do
    let(:expense) { create(:reimbursement_expense, report:, memo: "Test expense") }
    let!(:payout) { payout_for(expense) }

    let(:reverse_book_transfer) do
      [
        "/transfers/book",
        hash_including(
          idempotency_key: "#{payout.public_id}_reversed",
          amount: expense.amount_cents,
          sender_bank_account_id: ColumnService::Accounts::FS_OPERATING,
          receiver_bank_account_id: ColumnService::Accounts::FS_MAIN
        )
      ]
    end

    it "declines the pending transaction without a book transfer when pending" do
      expect(ColumnService).not_to receive(:post)

      expect(payout.reverse!).to be(true)

      expect(payout.reload).to be_reversed
      expect(payout.canonical_pending_transaction).to be_declined
    end

    it "posts a reverse book transfer when in transit" do
      payout.update_column(:aasm_state, "in_transit")

      expect(ColumnService).to receive(:post).with(*reverse_book_transfer)

      expect(payout.reverse!).to be(true)

      expect(payout.reload).to be_reversed
      expect(payout.canonical_pending_transaction).to be_declined
    end

    it "posts a reverse book transfer when settled" do
      payout.update_column(:aasm_state, "settled")

      expect(ColumnService).to receive(:post).with(*reverse_book_transfer)

      expect(payout.reverse!).to be(true)
      expect(payout.reload).to be_reversed
    end

    it "raises when already reversed" do
      payout.update_column(:aasm_state, "reversed")

      expect { payout.reverse! }.to raise_error(ArgumentError, /must be a pending, in transit, or settled/)
    end

    it "posts a reverse book transfer when the nightly job sent the payout after it was loaded" do
      # `payout` is still pending in memory. The nightly job moves the row on before we reverse,
      # so the lock's reload must pick that up and send the money back instead of just declining.
      described_class.find(payout.id).mark_in_transit!

      expect(ColumnService).to receive(:post).with(*reverse_book_transfer)

      expect(payout.reverse!).to be(true)
      expect(payout.reload).to be_reversed
    end
  end

  describe "the pending transaction's category" do
    it "is the expense's transaction category" do
      expense = create(:reimbursement_expense, report:, memo: "Flights", transaction_category_slug: "travel")

      payout = payout_for(expense)

      expect(payout.canonical_pending_transaction.category.slug).to eq("travel")
      expect(payout.canonical_pending_transaction.category_mapping).to be_manual
    end

    it "is bank fees for a fee expense" do
      expense = create(:reimbursement_expense, report:, memo: "Wire fee", type: "Reimbursement::Expense::Fee")

      payout = payout_for(expense)

      expect(payout.canonical_pending_transaction.category.slug).to eq("bank-fees")
      expect(payout.canonical_pending_transaction.category_mapping).to be_automatic
    end

    it "is left unset when the expense has no category" do
      expense = create(:reimbursement_expense, report:, memo: "Mystery")

      payout = payout_for(expense)

      expect(payout.canonical_pending_transaction.category).to be_nil
    end
  end
end
