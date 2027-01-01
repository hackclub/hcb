# frozen_string_literal: true

require "rails_helper"

RSpec.describe Reimbursement::Expense do
  describe "receipts for display" do
    def add_receipt(expense, created_at:)
      receipt = ::ReceiptService::Create.new(receiptable: expense, uploader: expense.report.user, attachments: [file_fixture("receipt.png")], upload_method: :receipts_page).run!.first
      receipt.update_columns(created_at:)
      receipt
    end

    it "lists an expense's receipts oldest first, tied back to the expense" do
      expense = create(:reimbursement_expense)
      newer = add_receipt(expense, created_at: 1.hour.ago)
      older = add_receipt(expense, created_at: 2.hours.ago)

      receipts = expense.receipts_for_display

      expect(receipts).to eq([older, newer])
      expect(receipts.first.association(:receiptable).target).to equal(expense)
    end

    it "loads the receipts of several expenses at once, including mileage expenses and ones without receipts" do
      report = create(:reimbursement_report)
      standard = create(:reimbursement_expense, report:)
      mileage = create(:reimbursement_expense, report:, type: "Reimbursement::Expense::Mileage")
      empty = create(:reimbursement_expense, report:)
      standard_receipt = add_receipt(standard, created_at: 1.hour.ago)
      mileage_receipt = add_receipt(mileage, created_at: 1.hour.ago)

      expenses = described_class.preload_receipts_for_display(report.expenses.order(:id).to_a)

      queries = 0
      ActiveSupport::Notifications.subscribed(->(*) { queries += 1 }, "sql.active_record") do
        expect(expenses.map(&:receipts_for_display)).to eq([[standard_receipt], [mileage_receipt], []])
      end
      expect(queries).to eq(0)
      expect(expenses.second.receipts_for_display.first.receiptable).to equal(expenses.second)
    end
  end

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

    it "accepts Grants only when the organization has card grants" do
      with_grants = create(:reimbursement_report, event: create(:event, plan_type: Event::Plan::HackClubAffiliate))
      without_grants = create(:reimbursement_report, event: create(:event, plan_type: Event::Plan::Standard))

      expect(build(:reimbursement_expense, report: with_grants, transaction_category_slug: "grants")).to be_valid
      expect(build(:reimbursement_expense, report: without_grants, transaction_category_slug: "grants")).not_to be_valid
    end

    # Otherwise an expense under Grants couldn't be approved or paid out.
    it "keeps an expense under Grants valid after the organization loses card grants" do
      event = create(:event, plan_type: Event::Plan::HackClubAffiliate)
      expense = create(:reimbursement_expense, report: create(:reimbursement_report, event:), transaction_category_slug: "grants")
      event.plan.update!(type: Event::Plan::Standard.name)

      expense = described_class.find(expense.id)
      expect(expense.report.event.plan.card_grants_enabled?).to be(false)
      expect(expense.update(memo: "Laptop grant")).to be(true)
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
