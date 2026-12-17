# frozen_string_literal: true

require "rails_helper"

RSpec.describe Ledger::RepaymentsController, type: :controller do
  include SessionSupport

  let(:event) { create(:event) }
  let(:user) { create(:user) }
  let(:expense) { create(:canonical_transaction, event:, amount_cents: -100_00, memo: "Pizza") }
  let(:income) { create(:canonical_transaction, event:, amount_cents: 100_00, memo: "Venmo from Sam") }

  before { create_session(user, verified: true) }

  context "as a member" do
    before { create(:organizer_position, event:, user:, role: :member) }

    describe "GET #candidates" do
      render_views

      context "for a splittable transfer" do
        include_context "a splittable transfer"

        it "offers smaller expenses as labelled checkboxes, including the remaining amount for a partly repaid expense" do
          deposit = create(:canonical_transaction, event:, amount_cents: 10_00)
          RepaymentService::Mark.new(ledger_item: deposit.ledger_item.reload, other_ledger_item_hashid: pizza.hashid, created_by: user).run
          tape
          create(:tag, event:)

          get :candidates, params: { item_id: incoming_item.hashid }

          page = Nokogiri::HTML5(response.body)
          expect(page.css('input[type="checkbox"]').pluck("value")).to match_array([pizza.hashid, tape.hashid])
          box = page.at_css("input[value='#{pizza.hashid}']")
          expect(box["aria-label"]).to include("Select #{pizza.memo}, $50.00 left to repay on")
          expect(box["data-transaction-selection-amount-param"]).to eq("50.00")
          expect(page.text).to include("$50.00 left to repay")
          expect(page.text).to include("2 expenses")
          expect(page.text).not_to include("Choose")
          expect(page.text).not_to include("+ Add tag")
        end

        it "shows the expense empty state" do
          get :candidates, params: { item_id: incoming_item.hashid }

          expect(response.body).to include("No matching expenses")
        end
      end

      it "lists unused income of up to the expense's amount for an expense" do
        income
        smaller = create(:canonical_transaction, event:, amount_cents: 50_00)
        larger = create(:canonical_transaction, event:, amount_cents: 150_00)

        get :candidates, params: { item_id: expense.ledger_item.hashid }

        expect(response).to be_successful
        expect(response.body).to include(%(value="#{income.ledger_item.hashid}"))
        expect(response.body).to include(%(value="#{smaller.ledger_item.hashid}"))
        expect(response.body).not_to include(%(value="#{larger.ledger_item.hashid}"))
      end

      it "lists unrepaid expenses with at least that much left to repay for income" do
        expense

        get :candidates, params: { item_id: income.ledger_item.hashid }

        expect(response.body).to include(%(value="#{expense.ledger_item.hashid}"))
        expect(response.body).to include(">Choose</button>")
        expect(response.body).not_to include("transaction-selection")
      end

      it "renders each candidate as a ledger row with a Choose button" do
        income

        get :candidates, params: { item_id: expense.ledger_item.hashid }

        # The memo links to the candidate's popover like a ledger row, and the row ends in the Choose button.
        expect(response.body).to include(ledger_item_path(income.ledger_item))
        expect(response.body).to include(%(id="#{ActionView::RecordIdentifier.dom_id(income.ledger_item, :badges)}"))
        expect(response.body).to include(%(aria-label="Choose #{income.ledger_item.memo}, $100.00 on #{income.ledger_item.datetime.strftime("%b %-d, %Y")}"))
      end

      it "doesn't make candidates drop targets for receipts" do
        income

        get :candidates, params: { item_id: expense.ledger_item.hashid }

        expect(response.body).not_to include("file-drop")
      end

      it "shows an empty state when nothing matches" do
        get :candidates, params: { item_id: expense.ledger_item.hashid }

        expect(response.body).to include("No transactions left to match")
      end
    end

    describe "POST #create" do
      it "marks income as a repayment of the chosen expense" do
        post :create, params: { item_id: income.ledger_item.hashid, other_ledger_item_id: expense.ledger_item.hashid }

        expect(flash[:success]).to eq("Marked as a repayment.")
        expect(response).to redirect_to(hcb_code_path(income.ledger_item.hcb_code))
        expect(income.ledger_item.reload.repaying_repayment.repaid_ledger_item).to eq(expense.ledger_item)
      end

      it "marks an expense as repaid by the chosen income" do
        post :create, params: { item_id: expense.ledger_item.hashid, other_ledger_item_id: income.ledger_item.hashid }

        expect(flash[:success]).to eq("Marked as repaid.")
        expect(expense.ledger_item.reload.repayments.sole.repaying_ledger_item).to eq(income.ledger_item)
      end

      context "from a transfer" do
        include_context "a splittable transfer"

        def choose(*items) = post :create, params: { item_id: incoming_item.hashid, other_ledger_item_ids: items.map(&:hashid) }

        it "links one expense the whole transfer fits in" do
          hotel = create(:canonical_transaction, event:, amount_cents: -100_00).ledger_item
          incoming_item

          expect { choose(hotel) }.not_to change(Disbursement, :count)
          expect(flash[:success]).to eq("Marked as a repayment.")
          expect(incoming_item.reload.repaying_repayment.repaid_ledger_item).to eq(hotel)
        end

        it "requests a reversal and a repayment for each of several expenses" do
          choose(pizza, tape)

          expect(flash[:success]).to eq("Requested a reversing transfer and 2 repayment transfers. HCB staff will review them together.")
          expect(original.repayment_split_transfers.map(&:repayment_split_role)).to contain_exactly(:reversal, :repayment, :repayment)
        end

        it "requests a remainder transfer too when the expenses come to less than the transfer" do
          choose(tape, tape)

          expect(flash[:success]).to eq("Requested a reversing transfer, 1 repayment transfer, and an internal transfer for the remainder. HCB staff will review them together.")
          expect(original.repayment_split_transfers.map { |d| [d.repayment_split_role, d.amount] }).to contain_exactly([:reversal, 100_00], [:repayment, 40_00], [:remainder, 60_00])
        end

        it "repays the last expense in part when the expenses come to more than the transfer" do
          other = create(:canonical_transaction, event:, amount_cents: -50_00).ledger_item

          choose(pizza, other)

          expect(flash[:success]).to eq("Requested a reversing transfer and 2 repayment transfers. HCB staff will review them together.")
          expect(original.repayment_split_transfers.map { |d| [d.repayment_split_role, d.amount] }).to contain_exactly([:reversal, 100_00], [:repayment, 60_00], [:repayment, 40_00])
        end
      end

      it "shows why a match was refused" do
        other_expense = create(:canonical_transaction, event:, amount_cents: -100_00)

        post :create, params: { item_id: expense.ledger_item.hashid, other_ledger_item_id: other_expense.ledger_item.hashid }

        expect(flash[:error]).to eq("That transaction can't be matched with this one.")
        expect(Repayment.count).to eq(0)
      end
    end
  end

  context "as a reader" do
    before { create(:organizer_position, event:, user:, role: :reader) }

    it "can't mark a repayment" do
      post :create, params: { item_id: income.ledger_item.hashid, other_ledger_item_id: expense.ledger_item.hashid }

      expect(Repayment.count).to eq(0)
      expect(flash[:error]).to be_present
    end
  end

  context "as someone outside the organization" do
    it "can't mark a repayment" do
      post :create, params: { item_id: income.ledger_item.hashid, other_ledger_item_id: expense.ledger_item.hashid }

      expect(Repayment.count).to eq(0)
    end
  end

  context "as a manager of another organization viewing a transparent one" do
    render_views

    let(:event) { create(:event, is_public: true) }

    before { create(:organizer_position, event: create(:event), user:, role: :manager) }

    it "doesn't show the amount of a transaction they can't link" do
      item = create(:canonical_transaction, event:, amount_cents: 123_45).ledger_item

      get :candidates, params: { item_id: item.hashid }

      expect(response).to be_successful
      expect(response.body).not_to include("123.45")
    end
  end
end
