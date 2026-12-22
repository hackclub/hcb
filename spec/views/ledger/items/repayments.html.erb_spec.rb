# frozen_string_literal: true

require "rails_helper"

RSpec.describe "ledger/items/_repayments" do
  let(:event) { create(:event) }
  let(:expense) { create(:canonical_transaction, event:, amount_cents: -100_00) }
  let(:income) { create(:canonical_transaction, event:, amount_cents: 100_00) }

  # View specs have no controller behind `allowed_to?`.
  before do
    without_partial_double_verification do
      allow(view).to receive(:allowed_to?).and_return(true)
    end
  end

  context "when the repayment was marked between two transactions on the ledger" do
    before do
      RepaymentService::Mark.new(ledger_item: income.ledger_item.reload, other_ledger_item_hashid: expense.ledger_item.reload.hashid, created_by: create(:organizer_position, event:, role: :member).user).run
    end

    it "links the expense to the income that repaid it" do
      render partial: "ledger/items/repayments", locals: { ledger_item: expense.ledger_item.reload }

      expect(rendered).to include("Repaid by")
      expect(rendered).to include(ledger_item_path(income.ledger_item))
      expect(rendered).to include("· $100.00 on")
      expect(rendered).not_to include("of $100.00")
    end

    it "says how much more than an expense settled for was repaid" do
      expense.ledger_item.update_columns(amount_cents: -80_00)
      render partial: "ledger/items/repayments", locals: { ledger_item: expense.ledger_item.reload }

      expect(rendered).to include("Repayments")
      expect(rendered).to include("$100.00")
      expect(rendered).to include("of $80.00")
      expect(rendered).to include("Repaid $20.00 more than it settled for")
    end

    context "when the viewer can't see the other transaction" do
      let(:expense) { create(:canonical_transaction, event:, amount_cents: -100_00, memo: "Hidden pizza") }
      let(:income) { create(:canonical_transaction, event:, amount_cents: 100_00, memo: "Hidden refund") }

      before do
        without_partial_double_verification do
          allow(view).to receive(:allowed_to?).and_return(false)
        end
      end

      it "doesn't link or name the income that repaid the expense" do
        render partial: "ledger/items/repayments", locals: { ledger_item: expense.ledger_item.reload }

        expect(rendered).to include("Repaid by")
        expect(rendered).to include("A transaction in #{ERB::Util.html_escape(event.name)}")
        expect(rendered).not_to include(ledger_item_path(income.ledger_item))
        expect(rendered).not_to match(/hidden refund/i)
        expect(rendered).not_to include("<a")
      end

      it "doesn't link or name the income in the breakdown" do
        expense.ledger_item.update_columns(amount_cents: -80_00)
        render partial: "ledger/items/repayments", locals: { ledger_item: expense.ledger_item.reload }

        expect(rendered).to include("Repayments")
        expect(rendered).to include("A transaction in #{ERB::Util.html_escape(event.name)}")
        expect(rendered).not_to include(ledger_item_path(income.ledger_item))
        expect(rendered).not_to match(/hidden refund/i)
        expect(rendered).not_to include("<a")
      end

      it "doesn't link, name, or give the cost of the expense the income repays" do
        expense.ledger_item.update_columns(amount_cents: -150_00)
        render partial: "ledger/items/repayments", locals: { ledger_item: income.ledger_item.reload }

        expect(rendered).to include("Repays")
        expect(rendered).to include("A transaction in #{ERB::Util.html_escape(event.name)}")
        expect(rendered).to include("· $100.00 on")
        expect(rendered).not_to include(ledger_item_path(expense.ledger_item))
        expect(rendered).not_to match(/hidden pizza/i)
        expect(rendered).not_to include("$150.00")
        expect(rendered).not_to include("<a")
      end
    end

    it "links the income to the expense it repays" do
      render partial: "ledger/items/repayments", locals: { ledger_item: income.ledger_item.reload }

      expect(rendered).to include("Repays")
      expect(rendered).to include(ledger_item_path(expense.ledger_item))
      expect(rendered).to include("· $100.00 on")
    end
  end

  context "when the expense has been partly repaid" do
    let(:income) { create(:canonical_transaction, event:, amount_cents: 40_00) }

    before do
      RepaymentService::Mark.new(ledger_item: income.ledger_item.reload, other_ledger_item_hashid: expense.ledger_item.reload.hashid, created_by: create(:organizer_position, event:, role: :member).user).run
    end

    it "shows a breakdown and what's left to repay on the expense" do
      render partial: "ledger/items/repayments", locals: { ledger_item: expense.ledger_item.reload }

      expect(rendered).to include("Repayments")
      expect(rendered).to include("$40.00")
      expect(rendered).to include("of $100.00")
      expect(rendered).to include("$60.00 left to repay")
    end

    it "shows how much of the expense the income repays" do
      render partial: "ledger/items/repayments", locals: { ledger_item: income.ledger_item.reload }

      expect(rendered).to include("· $40.00 of $100.00 on")
    end
  end

  context "when multiple transactions repay the same expense in full" do
    let(:first_income) { create(:canonical_transaction, event:, amount_cents: 40_00) }
    let(:second_income) { create(:canonical_transaction, event:, amount_cents: 60_00) }

    before do
      member = create(:organizer_position, event:, role: :member).user
      RepaymentService::Mark.new(ledger_item: first_income.ledger_item.reload, other_ledger_item_hashid: expense.ledger_item.reload.hashid, created_by: member).run
      RepaymentService::Mark.new(ledger_item: second_income.ledger_item.reload, other_ledger_item_hashid: expense.ledger_item.reload.hashid, created_by: member).run
    end

    it "shows the aligned breakdown with the combined total" do
      render partial: "ledger/items/repayments", locals: { ledger_item: expense.ledger_item.reload }

      expect(rendered).to include("Repayments")
      expect(rendered).to include(ledger_item_path(first_income.ledger_item))
      expect(rendered).to include(ledger_item_path(second_income.ledger_item))
      expect(rendered).to include("Fully repaid")
      expect(rendered).to include("of $100.00")
    end
  end
end
