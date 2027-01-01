# frozen_string_literal: true

require "rails_helper"

RSpec.describe Ledger::RepaymentsController, type: :controller do
  include SessionSupport

  let(:event) { create(:event) }
  let_it_be(:user) { create(:user) }
  let(:expense) { create(:canonical_transaction, event:, amount_cents: -100_00, memo: "Pizza") }
  let(:income) { create(:canonical_transaction, event:, amount_cents: 100_00, memo: "Venmo from Sam") }

  before { create_session(user, verified: true) }

  context "as a member" do
    before { create(:organizer_position, event:, user:, role: :member) }

    describe "GET #candidates" do
      render_views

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
      end

      it "renders each candidate as a ledger row with a Choose button" do
        income

        get :candidates, params: { item_id: expense.ledger_item.hashid }

        # The memo links to the candidate's popover like a ledger row, and the row ends in the Choose button.
        expect(response.body).to include(ledger_item_path(income.ledger_item))
        expect(response.parsed_body.at_css(".#{ActionView::RecordIdentifier.dom_id(income.ledger_item, :badges)}")).to be_present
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

  context "on a transfer from another organization, as a member of both organizations" do
    let(:sender) { create(:event) }
    let(:transfer) { create(:disbursement, :deposited, source_event: sender, event:, amount: 150_00) }
    let(:income) { create(:canonical_transaction, event:, amount_cents: 150_00) }
    let!(:snacks) { create(:canonical_transaction, event:, amount_cents: -50_00, memo: "Snacks") }

    before do
      create(:organizer_position, event: sender, user:, role: :member)
      create(:organizer_position, event:, user:, role: :member)
      income.ledger_item.update_columns(linked_object_type: "Disbursement::Incoming", linked_object_id: transfer.id)
      expense
    end

    def mark_transfer(amounts)
      post :create, params: { item_id: income.ledger_item.reload.hashid, repaid_amounts: amounts.to_h { |t, amount| [t.ledger_item.reload.hashid, amount] } }
    end

    it "splits it into auto-approved repayments of each expense picked" do
      mark_transfer(expense => "100.00", snacks => "50.00")

      split = Repayment::Split.sole
      expect(flash[:success]).to include("2 repayments")
      expect(split.repayments.map(&:repaid_ledger_item)).to contain_exactly(expense.ledger_item, snacks.ledger_item)
      expect(split.disbursements.reload).to all(be_pending)
    end

    it "links it directly when one expense is picked for the whole transfer" do
      big = create(:canonical_transaction, event:, amount_cents: -200_00)

      mark_transfer(big => "150.00")

      expect(flash[:success]).to eq("Marked as a repayment.")
      expect(income.ledger_item.reload.repaying_repayment.repaid_ledger_item).to eq(big.ledger_item)
      expect(Repayment::Split.count).to eq(0)
    end

    it "splits when one expense is picked for less than the transfer, keeping the rest as an internal transfer" do
      mark_transfer(expense => "100.00")

      split = Repayment::Split.sole
      expect(flash[:success]).to include("1 repayment and a $50.00 transfer")
      expect(split.repayments.sole.repaid_ledger_item).to eq(expense.ledger_item)
      expect(split.remainder.amount).to eq(50_00)
      expect(split.disbursements.reload).to all(be_pending)
    end

    it "shows why a split over the transfer amount was refused" do
      big = create(:canonical_transaction, event:, amount_cents: -200_00)

      mark_transfer(big => "160.00")

      expect(flash[:error]).to include("more than the transfer's $150.00")
      expect(Repayment::Split.count).to eq(0)
    end
  end

  # Splitting or marking a transfer changes both organizations' books, so it
  # takes membership in both (or an admin), whatever else the user can see.
  context "on a transfer from another organization, by role" do
    let(:sender) { create(:event) }
    let(:transfer) { create(:disbursement, :deposited, source_event: sender, event:, amount: 150_00) }
    let(:income) { create(:canonical_transaction, event:, amount_cents: 150_00) }
    let!(:big) { create(:canonical_transaction, event:, amount_cents: -200_00, memo: "Venue") }

    before do
      income.ledger_item.update_columns(linked_object_type: "Disbursement::Incoming", linked_object_id: transfer.id)
      expense
    end

    def role(organization, role) = create(:organizer_position, event: organization, user:, role:)

    def split_request
      post :create, params: { item_id: income.ledger_item.reload.hashid, repaid_amounts: { expense.ledger_item.reload.hashid => "100.00" } }
    end

    def link_request
      post :create, params: { item_id: income.ledger_item.reload.hashid, repaid_amounts: { big.ledger_item.reload.hashid => "150.00" } }
    end

    def nothing_created = [Repayment, Repayment::Split, Disbursement.where.not(id: transfer.id)].map(&:count)

    shared_examples "refused" do
      it "can't split it or link it" do
        split_request
        expect(flash[:success]).to be_nil
        expect(flash[:error]).to be_present

        link_request
        expect(flash[:success]).to be_nil
        expect(flash[:error]).to be_present

        expect(nothing_created).to eq([0, 0, 0])
        expect(expense.ledger_item.reload.unrepaid_cents).to eq(100_00)
      end

      it "can't list what it could repay" do
        get :candidates, params: { item_id: income.ledger_item.reload.hashid }

        expect(response.body).not_to include(big.ledger_item.hashid)
        expect(response.body).not_to include("Venue")
      end
    end

    context "as a reader of both" do
      before { [event, sender].each { |organization| role(organization, :reader) } }

      it_behaves_like "refused"
    end

    context "as an auditor" do
      let(:user) { create(:user, :make_auditor) }

      it_behaves_like "refused"
    end

    context "as a member of only the recipient" do
      before { role(event, :member) }

      it_behaves_like "refused"
    end

    context "as a member of only the sender" do
      before { role(sender, :member) }

      it_behaves_like "refused"
    end

    context "as a member of only the sender, when the recipient is transparent" do
      let(:event) { create(:event, is_public: true) }

      before { role(sender, :member) }

      it_behaves_like "refused"
    end

    context "as a manager of only the recipient" do
      before { role(event, :manager) }

      it_behaves_like "refused"
    end

    context "as a manager of only the sender, with read access to the recipient" do
      before do
        role(sender, :manager)
        role(event, :reader)
      end

      it_behaves_like "refused"
    end

    context "as a member of both" do
      before { [event, sender].each { |organization| role(organization, :member) } }

      it "can split it" do
        split_request

        expect(flash[:error]).to be_nil
        expect(Repayment::Split.sole.repayments.sole.repaid_ledger_item).to eq(expense.ledger_item)
      end

      it "can link it" do
        link_request

        expect(flash[:success]).to eq("Marked as a repayment.")
        expect(income.ledger_item.reload.repaying_repayment.repaid_ledger_item).to eq(big.ledger_item)
      end
    end

    context "as a member of both, with more expenses than can be repaid at once" do
      before { [event, sender].each { |organization| role(organization, :member) } }

      it "is told the limit, however many are sent" do
        post :create, params: { item_id: income.ledger_item.reload.hashid, repaid_amounts: Array.new(1_001) { |i| ["expense#{i}", "0.01"] }.to_h }

        expect(flash[:error]).to eq("You can repay up to 15 expenses at a time.")
        expect(nothing_created).to eq([0, 0, 0])
      end
    end
  end

  context "as a manager of another organization viewing a transparent one" do
    let(:event) { create(:event, is_public: true) }

    before { create(:organizer_position, event: create(:event), user:, role: :manager) }

    it "can't list candidates on another organization's ledger" do
      item = create(:canonical_transaction, event:, amount_cents: 123_45).ledger_item

      get :candidates, params: { item_id: item.hashid }

      expect(response).not_to be_successful
      expect(flash[:error]).to be_present
    end
  end
end
