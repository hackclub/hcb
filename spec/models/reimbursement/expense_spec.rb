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

  describe "mileage on a report that isn't paid in USD" do
    let(:report) { create(:reimbursement_report, currency: "EUR") }
    let(:mileage) { "Reimbursement::Expense::Mileage" }

    it "is refused when the expense is created" do
      expense = report.expenses.build(type: mileage, value: 10)

      expect(expense).not_to be_valid
      expect(expense.errors[:type]).to eq(["can't be mileage because this report is paid in EUR, not USD"])
    end

    it "is refused when a standard expense is switched to mileage" do
      expense = described_class.find(create(:reimbursement_expense, report:).id)

      expect(expense.update(type: mileage)).to be(false)
      expect(expense.errors[:type]).to be_present
    end

    it "is refused when a mileage expense is moved from a USD report" do
      expense = create(:reimbursement_expense, type: mileage)

      expect(expense.update(reimbursement_report_id: report.id, expense_number: nil)).to be(false)
      expect(expense.errors[:type]).to be_present
    end

    it "doesn't block other changes to an existing mileage expense" do
      expense = create(:reimbursement_expense, type: mileage)
      expense.report.update_columns(currency: "EUR")

      expect(described_class.find(expense.id).update(memo: "Drive to the venue")).to be(true)
    end

    it "allows standard expenses, and mileage in USD" do
      expect(report.expenses.build(value: 10)).to be_valid
      expect(create(:reimbursement_report).expenses.build(type: mileage, value: 10)).to be_valid
    end
  end
end
