# frozen_string_literal: true

require "rails_helper"

RSpec.describe Reimbursement::Expense do
  describe "transaction_category_slug" do
    it "accepts a category the form offers" do
      expect(build(:reimbursement_expense, transaction_category_slug: "server-hosting")).to be_valid
    end

    it "rejects a transaction category the form doesn't offer" do
      expense = build(:reimbursement_expense, transaction_category_slug: "internal-transfer")

      expect(expense).not_to be_valid
      expect(expense.errors[:transaction_category_slug]).to be_present
    end

    it "rejects a slug that isn't a transaction category" do
      expense = build(:reimbursement_expense, transaction_category_slug: "snacks")

      expect(expense).not_to be_valid
      expect(expense.errors[:transaction_category_slug]).to be_present
    end

    it "can be blank" do
      expect(build(:reimbursement_expense, transaction_category_slug: nil)).to be_valid
    end

    it "is bank fees for a fee, whatever the column holds" do
      fee = build(:reimbursement_expense, type: "Reimbursement::Expense::Fee", transaction_category_slug: nil)

      expect(fee.transaction_category_slug).to eq("bank-fees")
      expect(fee.transaction_category_assignment_strategy).to eq("automatic")
      expect(fee.missing_category?).to be(false)
      expect(fee).to be_valid
    end

    it "counts as picked by the reimbursee otherwise" do
      expect(build(:reimbursement_expense).transaction_category_assignment_strategy).to eq("manual")
    end

    it "sends an approved expense back to pending when it changes" do
      expense = create(:reimbursement_expense, memo: "Hotel", transaction_category_slug: "travel")
      expense.update_column(:aasm_state, "approved")

      expense.update!(transaction_category_slug: "food-fun")

      expect(expense).to be_pending
    end
  end
end
