# frozen_string_literal: true

require "rails_helper"

RSpec.describe Api::V4::RepayableTransactionsController do
  render_views

  let(:user) { create(:user) }
  let(:event) { create(:event) }
  let(:scopes) { nil }

  before do
    create(:organizer_position, user:, event:)
    token = scopes ? create(:api_token, user:, scopes:) : create(:api_token, user:)
    request.headers["Authorization"] = "Bearer #{token.token}"
  end

  def list(**params)
    get :index, params: { event_id: event.public_id, **params }, as: :json
  end

  describe "#index" do
    [false, true].each do |ledger_engine|
      it "lists unrepaid expenses with what's left of each (ledger engine #{ledger_engine ? "on" : "off"})" do
        ledger_engine ? Flipper.enable(described_class::LEDGER_ENGINE_FLAG, user) : Flipper.disable(described_class::LEDGER_ENGINE_FLAG)
        expense = create(:canonical_transaction, event:, amount_cents: -100_00)
        create(:canonical_transaction, event:, amount_cents: 50_00) # money in isn't repayable

        list

        expect(response).to have_http_status(:ok)
        expect(response.parsed_body["data"].map { |t| [t["id"], t["unrepaid_amount_cents"]] }).to eq([[expense.local_hcb_code.public_id, 100_00]])
        expect(response.parsed_body["total_count"]).to eq(1)
      end
    end

    it "shows what's left of a partly repaid expense and leaves out a fully repaid one" do
      partly = create(:canonical_transaction, event:, amount_cents: -100_00)
      fully = create(:canonical_transaction, event:, amount_cents: -30_00)
      [[partly, 40_00], [fully, 30_00]].each do |expense, cents|
        income = create(:canonical_transaction, event:, amount_cents: cents)
        # Skips the checks on the money in, which this list doesn't care about.
        Repayment.new(repaying_ledger_item: income.ledger_item.reload, repaid_ledger_item: expense.ledger_item.reload, amount_cents: cents).save!(validate: false)
      end

      list

      expect(response.parsed_body["data"].map { |t| [t["id"], t["unrepaid_amount_cents"]] }).to eq([[partly.local_hcb_code.public_id, 60_00]])
    end

    it "pages with `after`, which takes either kind of id" do
      older = create(:canonical_transaction, event:, amount_cents: -10_00)
      newer = create(:canonical_transaction, event:, amount_cents: -20_00)
      # Same time, so `id` decides the order. `update_all` skips the callback that recalculates `datetime`.
      Ledger::Item.where(id: [older.ledger_item.id, newer.ledger_item.id]).update_all(datetime: 1.day.ago)

      list(limit: 1)
      first_page = response.parsed_body

      expect(first_page["data"].pluck("id")).to eq([newer.local_hcb_code.public_id])
      expect(first_page["has_more"]).to be(true)

      [newer.local_hcb_code.public_id, newer.ledger_item.reload.public_id].each do |after|
        list(limit: 1, after:)

        expect(response.parsed_body["data"].pluck("id")).to eq([older.local_hcb_code.public_id])
        expect(response.parsed_body["has_more"]).to be(false)
      end
    end

    it "rejects an `after` that isn't one of the expenses" do
      list(after: "txn_doesnotexist")

      expect(response).to have_http_status(:bad_request)
    end

    it "is forbidden to someone who can't see the ledger, even if they could send it a repayment" do
      # Public organizations accept transfers from anyone, but only their
      # members can see their ledger.
      public_event = create(:event, is_public: true)
      create(:canonical_transaction, event: public_event, amount_cents: -100_00)

      get :index, params: { event_id: public_event.public_id }, as: :json

      expect(response).to have_http_status(:forbidden)
    end

    context "with a restricted token without ledgers:read" do
      let(:scopes) { "restricted transfers:write" }

      it "is forbidden" do
        list

        expect(response).to have_http_status(:forbidden)
      end
    end
  end
end
