# frozen_string_literal: true

require "rails_helper"

RSpec.describe Reimbursement::ExpensePayoutService::ProcessSingle do
  let_it_be(:event) { create(:event) }
  let_it_be(:report) { create(:reimbursement_report, event:) }
  let(:expense) { create(:reimbursement_expense, report:, memo: "Test expense") }

  let!(:payout) do
    expense.update_column(:aasm_state, "approved")
    report.update_column(:aasm_state, "reimbursement_approved")

    Reimbursement::ExpensePayout.create!(amount_cents: -expense.amount_cents, event:, expense:)
  end

  it "sends the book transfer and marks the payout in transit" do
    expect(ColumnService).to receive(:post).with(
      "/transfers/book",
      hash_including(
        idempotency_key: payout.public_id,
        amount: expense.amount_cents,
        sender_bank_account_id: ColumnService::Accounts::FS_MAIN,
        receiver_bank_account_id: ColumnService::Accounts::FS_OPERATING
      )
    )

    expect(described_class.new(expense_payout_id: payout.id).run).to be(true)
    expect(payout.reload).to be_in_transit
  end

  it "raises when the payout is not pending" do
    payout.update_column(:aasm_state, "in_transit")

    expect { described_class.new(expense_payout_id: payout.id).run }.to raise_error(ActiveRecord::RecordNotFound)
  end

  it "does not send the book transfer when the payout was reversed after it was loaded" do
    service = described_class.new(expense_payout_id: payout.id)
    # Load the row before the reversal lands, as the nightly job would have.
    service.send(:expense_payout)

    Reimbursement::ExpensePayout.find(payout.id).reverse!

    expect(ColumnService).not_to receive(:post)

    expect(service.run).to be(false)
    expect(payout.reload).to be_reversed
  end
end
