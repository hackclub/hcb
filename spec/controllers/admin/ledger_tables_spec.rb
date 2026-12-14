# frozen_string_literal: true

require "rails_helper"

# See spec/support/admin_ui_parity_helpers.rb.
RSpec.describe AdminController, type: :controller do
  include SessionSupport
  include AdminUiParityHelpers
  render_views

  before do
    admin = create(:user, :make_admin)
    Flipper.enable(Admin::SidebarLayout::FLAG, admin)
    create_session(admin, verified: true)
  end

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
      # Outgoing, so it can pay for a Wise transfer.
      transaction = create(:canonical_transaction, amount_cents: -100_00, transaction_source: create(:raw_csv_transaction))

      get :transaction, params: { id: transaction.id }

      expect(response).to have_http_status(:ok)
      expect(form_fields("post", set_wise_transfer_path(transaction))).to eq(%w[wise_transfer_id])
    end

    it "#transaction maps an incoming transaction as a Wise transfer's return instead" do
      transaction = create(:canonical_transaction, amount_cents: 100_00, transaction_source: create(:raw_csv_transaction))

      get :transaction, params: { id: transaction.id }

      expect(response).to have_http_status(:ok)
      expect(form_fields("post", set_wise_transfer_return_path(transaction))).to eq(%w[reason wise_transfer_id])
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

    it "renders #index with the sidebar flag" do
      admin = create(:user, :make_admin)
      Flipper.enable(Admin::SidebarLayout::FLAG, admin)
      create_session(admin, verified: true)

      get :index

      expect(response).to have_http_status(:ok)
    end
  end
end
