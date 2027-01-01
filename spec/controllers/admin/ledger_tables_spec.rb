# frozen_string_literal: true

require "rails_helper"

# See spec/support/admin_form_contract_helpers.rb.
RSpec.describe AdminController, type: :controller do
  include SessionSupport
  include AdminFormContractHelpers
  render_views

  before { create_session(create(:user, :make_admin), verified: true) }

  describe "index filter forms submit the params the controller reads" do
    {
      ledger: %w[amount event_id exclude_spending exclude_top_ups mapped_by_human q unmapped user_id],
      ledger_items: %w[amount nonzero q unmapped],
      pending_ledger: %w[event_id q unsettled],
      raw_transactions: %w[unique_bank_identifier],
    }.each do |action, expected|
      it "##{action}" do
        get action

        expect(response).to have_http_status(:ok)
        path = "/admin/#{action}"
        expect(form_fields("get", path)).to eq(expected.sort)
      end
    end
  end

  describe "pages without a filter form" do
    it "#transaction" do
      transaction = create(:canonical_transaction, transaction_source: create(:raw_csv_transaction))

      get :transaction, params: { id: transaction.id }

      expect(response).to have_http_status(:ok)
      expect(form_fields("post", set_wise_transfer_path(transaction))).to eq(%w[wise_transfer_id])
    end

    it "#transaction escapes HTML in the journey and leaves its colors to the theme" do
      memo = "<img src=x onerror=alert(1)>"
      transaction = create(:canonical_transaction, memo:, transaction_source: create(:raw_csv_transaction))

      get :transaction, params: { id: transaction.id }

      journey = page.css("section").find { |section| section.at_css("h3")&.text == "Journey" }
      expect(journey.text).to include(memo)
      expect(journey.css("img, [style]")).to be_empty
    end

    it "#transaction shows a mapped transaction's receipts" do
      transaction = create(:canonical_transaction, transaction_source: create(:raw_csv_transaction), event: create(:event))

      get :transaction, params: { id: transaction.id }

      expect(response).to have_http_status(:ok)
      expect(page.css("h3").map(&:text)).to include("Receipts")
    end

    it "#merchant_memo_check" do
      allow(YellowPages::Merchant).to receive(:merchants).and_return({ "123456" => { name: "Hack Club Cafe" } })

      get :merchant_memo_check

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("Hack Club Cafe")
    end
  end
end

[
  Admin::ColumnStatementsController,
  Admin::LedgerAuditsController,
  Admin::LedgerAudits::TasksController,
].each do |controller_class|
  RSpec.describe controller_class, type: :controller do
    include SessionSupport
    render_views

    it "renders #index" do
      admin = create(:user, :make_admin)
      create_session(admin, verified: true)

      get :index

      expect(response).to have_http_status(:ok)
    end
  end
end
