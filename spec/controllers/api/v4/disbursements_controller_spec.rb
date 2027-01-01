# frozen_string_literal: true

require "rails_helper"

RSpec.describe Api::V4::DisbursementsController do
  render_views

  let_it_be(:user) { create(:user) }
  let_it_be(:source_event) { create(:event, :with_positive_balance) }
  let_it_be(:destination_event) { create(:event) }

  before_all do
    create(:organizer_position, user:, event: source_event)
    create(:organizer_position, user:, event: destination_event)
  end

  before do
    token = create(:api_token, user:)
    request.headers["Authorization"] = "Bearer #{token.plaintext_token}"
  end

  describe "#create" do
    it "makes an internal transfer" do
      post(:create, params: { event_id: source_event.public_id, to_organization_id: destination_event.public_id, name: "Test", amount_cents: 100_00 }, as: :json)

      expect(response).to have_http_status(:created)
      disbursement = Disbursement.last
      expect(disbursement.transfer_type).to eq("transfer")
      expect(disbursement.source_transaction_category.slug).to eq("internal-transfer")
    end

    context "repaying a transaction" do
      let(:expense) { create(:canonical_transaction, event: destination_event, amount_cents: -100_00, memo: "Pizza", category_slug: "food-fun") }

      def repay(**params)
        post(:create, params: { event_id: source_event.public_id, to_organization_id: destination_event.public_id, name: "Repaying pizza", amount_cents: 100_00, transfer_type: "repayment", **params }, as: :json)
      end

      it "repays the transaction and categorizes both sides" do
        repay(repaid_transaction_id: expense.local_hcb_code.public_id)

        expect(response).to have_http_status(:created)
        expect(response.parsed_body["transfer_type"]).to eq("repayment")
        expect(response.parsed_body["repays"]).to eq([{ "id" => expense.local_hcb_code.public_id, "ledger_item_id" => expense.ledger_item.public_id, "amount_cents" => 100_00 }])

        disbursement = Disbursement.last
        expect(disbursement.repaid_ledger_item).to eq(expense.ledger_item)
        expect(disbursement.source_transaction_category.slug).to eq("food-fun")
        expect(expense.reload.category.slug).to eq("food-fun")
      end

      it "repays part of a transaction" do
        repay(repaid_transaction_id: expense.local_hcb_code.public_id, amount_cents: 40_00)

        expect(response).to have_http_status(:created)
        expect(response.parsed_body["repays"]).to eq([{ "id" => expense.local_hcb_code.public_id, "ledger_item_id" => expense.ledger_item.public_id, "amount_cents" => 40_00 }])
        expect(Repayment.unrepaid_cents_by_item([expense.ledger_item.reload])).to eq(expense.ledger_item.id => 60_00)
      end

      it "defaults the amount to what's left and names the transfer after the transaction" do
        repay(repaid_transaction_id: expense.local_hcb_code.public_id, amount_cents: nil, name: nil)

        expect(response).to have_http_status(:created)
        expect(Disbursement.last).to have_attributes(amount: 100_00, name: "Repaying #{expense.ledger_item.memo}")
      end

      it "requires the transaction being repaid" do
        repay

        expect(response).to have_http_status(:bad_request)
        expect(response.parsed_body["messages"]).to eq(["Choose the transaction you're repaying."])
        expect(Disbursement.count).to eq(0)
      end

      it "won't repay a transaction that's already been repaid" do
        income = create(:canonical_transaction, event: destination_event, amount_cents: 100_00)
        RepaymentService::Mark.new(ledger_item: income.ledger_item.reload, other_ledger_item_hashid: expense.ledger_item.reload.hashid, created_by: user).run

        repay(repaid_transaction_id: expense.local_hcb_code.public_id)

        expect(response).to have_http_status(:bad_request)
        expect(response.parsed_body["messages"]).to eq(["That transaction can no longer be repaid."])
        expect(Disbursement.count).to eq(0)
      end

      it "takes a ledger item id for the transaction being repaid" do
        repay(repaid_transaction_id: expense.ledger_item.reload.public_id)

        expect(response).to have_http_status(:created)
        expect(Disbursement.last.repaid_ledger_item).to eq(expense.ledger_item)
      end

      it "won't repay a transaction that doesn't exist" do
        repay(repaid_transaction_id: "txn_doesnotexist")

        expect(response).to have_http_status(:bad_request)
        expect(response.parsed_body["messages"]).to eq(["That transaction can no longer be repaid."])
        expect(Disbursement.count).to eq(0)
      end

      it "won't repay a transaction from another organization, even one the user can see" do
        # The user is a member of the source, so this checks the lookup is
        # limited to the recipient's expenses, not to what the user can see.
        elsewhere = create(:canonical_transaction, event: source_event, amount_cents: -100_00)

        repay(repaid_transaction_id: elsewhere.local_hcb_code.public_id)

        expect(response).to have_http_status(:bad_request)
        expect(response.parsed_body["messages"]).to eq(["That transaction can no longer be repaid."])
        expect(Disbursement.count).to eq(0)
      end

      it "rejects an unknown transfer type" do
        repay(transfer_type: "gift", repaid_transaction_id: expense.local_hcb_code.public_id)

        expect(response).to have_http_status(:bad_request)
        expect(Disbursement.count).to eq(0)
      end

      it "hides the repaid transaction when the user can't see the recipient's ledger" do
        # Public organizations accept transfers from anyone, but only their
        # members can see their ledger.
        public_event = create(:event, is_public: true)
        public_expense = create(:canonical_transaction, event: public_event, amount_cents: -100_00)

        post(:create, params: { event_id: source_event.public_id, to_organization_id: public_event.public_id, name: "Repaying", amount_cents: 100_00, transfer_type: "repayment", repaid_transaction_id: public_expense.local_hcb_code.public_id }, as: :json)

        expect(response).to have_http_status(:created)
        expect(Disbursement.last.repaid_ledger_item).to eq(public_expense.ledger_item)
        expect(response.parsed_body["repays"]).to eq([{ "id" => nil, "ledger_item_id" => nil, "amount_cents" => 100_00 }])
      end

      it "is forbidden without access to the recipient's transactions" do
        private_event = create(:event, is_public: false)
        private_expense = create(:canonical_transaction, event: private_event, amount_cents: -100_00)

        post(:create, params: { event_id: source_event.public_id, to_organization_id: private_event.public_id, name: "Repaying", amount_cents: 100_00, transfer_type: "repayment", repaid_transaction_id: private_expense.local_hcb_code.public_id }, as: :json)

        expect(response).to have_http_status(:forbidden)
        expect(Disbursement.count).to eq(0)
      end
    end

    context "sending a payment" do
      def pay(**params)
        post(:create, params: { event_id: source_event.public_id, to_organization_id: destination_event.public_id, name: "Paying for pizza", amount_cents: 100_00, transfer_type: "payment", **params }, as: :json)
      end

      it "categorizes both sides with the chosen category" do
        pay(payment_category_slug: "food-fun")

        expect(response).to have_http_status(:created)
        expect(response.parsed_body["transfer_type"]).to eq("payment")

        disbursement = Disbursement.last
        expect(disbursement).to be_transfer_type_payment
        expect(disbursement.source_transaction_category.slug).to eq("food-fun")
        expect(disbursement.destination_transaction_category.slug).to eq("food-fun")
      end

      it "requires a category organizers can pick" do
        [nil, "internal-transfer", "repayment"].each do |slug|
          pay(payment_category_slug: slug)

          expect(response).to have_http_status(:bad_request)
          expect(response.parsed_body["messages"]).to eq(["Choose a category for this payment."])
        end
        expect(Disbursement.count).to eq(0)
      end
    end

    it "ignores a payment category on a plain transfer" do
      post(:create, params: { event_id: source_event.public_id, to_organization_id: destination_event.public_id, name: "Test", amount_cents: 100_00, payment_category_slug: "food-fun" }, as: :json)

      expect(response).to have_http_status(:created)
      expect(Disbursement.last.source_transaction_category.slug).to eq("internal-transfer")
    end

    it "only fronts transfers into organizations the user manages" do
      user = create(:user)
      source_event = create(:event, :with_positive_balance, organizers: [user], plan_type: Event::Plan::HackClubAffiliate)
      own_event = create(:event, organizers: [user])
      public_event = create(:event)

      token = create(:api_token, user:)
      request.headers["Authorization"] = "Bearer #{token.plaintext_token}"

      post(:create, params: { event_id: source_event.public_id, to_organization_id: own_event.public_id, name: "Own", amount_cents: 40_00 }, as: :json)
      expect(response).to have_http_status(:created)
      expect(Disbursement.last.canonical_pending_transactions.map(&:fronted)).to eq([true, true])

      post(:create, params: { event_id: source_event.public_id, to_organization_id: public_event.public_id, name: "Public", amount_cents: 40_00 }, as: :json)
      expect(response).to have_http_status(:created)
      expect(Disbursement.last.canonical_pending_transactions.map(&:fronted)).to eq([false, false])
    end
  end

  describe "#create_repayments" do
    let(:pizza) { create(:canonical_transaction, event: destination_event, amount_cents: -100_00, memo: "Pizza") }
    let(:soda) { create(:canonical_transaction, event: destination_event, amount_cents: -20_00, memo: "Soda") }

    def repay_all(**params)
      post(:create_repayments, params: { event_id: source_event.public_id, to_organization_id: destination_event.public_id, **params }, as: :json)
    end

    it "makes a transfer for each transaction, repaying what's left of it" do
      repay_all(repaid_transaction_ids: [pizza.local_hcb_code.public_id, soda.ledger_item.reload.public_id])

      expect(response).to have_http_status(:created)
      expect(response.parsed_body["data"].map { |t| [t["transfer_type"], t["repays"].sole["id"], t["amount_cents"]] }).to contain_exactly(
        ["repayment", pizza.local_hcb_code.public_id, 100_00],
        ["repayment", soda.local_hcb_code.public_id, 20_00]
      )
      expect(Disbursement.count).to eq(2)
    end

    it "takes the total as the amount" do
      repay_all(repaid_transaction_ids: [pizza.local_hcb_code.public_id, soda.local_hcb_code.public_id], amount_cents: 120_00)

      expect(response).to have_http_status(:created)
      expect(Disbursement.sum(:amount)).to eq(120_00)
    end

    it "requires the amount to match the total" do
      repay_all(repaid_transaction_ids: [pizza.local_hcb_code.public_id, soda.local_hcb_code.public_id], amount_cents: 50_00)

      expect(response).to have_http_status(:bad_request)
      expect(response.parsed_body["messages"]).to eq(["Amount must match the selected expense total. Review your selection and try again."])
      expect(Disbursement.count).to eq(0)
    end

    it "makes none when one can't be repaid" do
      repay_all(repaid_transaction_ids: [pizza.local_hcb_code.public_id, "txn_doesnotexist"])

      expect(response).to have_http_status(:bad_request)
      expect(response.parsed_body["messages"]).to eq(["One or more of those transactions can no longer be repaid."])
      expect(Disbursement.count).to eq(0)
    end

    it "repays part of a single transaction" do
      repay_all(repaid_transaction_ids: [pizza.local_hcb_code.public_id], amount_cents: 40_00, name: "Half the pizza")

      expect(response).to have_http_status(:created)
      expect(response.parsed_body["data"].sole).to include("reason" => "Half the pizza", "amount_cents" => 40_00)
    end

    it "requires the ids" do
      repay_all

      expect(response).to have_http_status(:bad_request)
      expect(response.parsed_body["messages"]).to eq(["Choose the transaction you're repaying."])
      expect(Disbursement.count).to eq(0)
    end

    it "is forbidden without access to the recipient's transactions" do
      private_event = create(:event, is_public: false)
      private_expense = create(:canonical_transaction, event: private_event, amount_cents: -100_00)

      post(:create_repayments, params: { event_id: source_event.public_id, to_organization_id: private_event.public_id, repaid_transaction_ids: [private_expense.local_hcb_code.public_id] }, as: :json)

      expect(response).to have_http_status(:forbidden)
      expect(Disbursement.count).to eq(0)
    end
  end
end
