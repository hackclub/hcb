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

  describe "creation forms submit the params the controller reads" do
    it "manual raw transaction posts the same four params" do
      get :raw_transaction_new

      expect(form_fields("post", raw_transaction_create_admin_index_path))
        .to eq(%w[amount date memo unique_bank_identifier])
      # Was a free-text field with a YYYY-MM-DD placeholder; a date input
      # submits the same format, which the service already parses.
      expect(page.at_css("input[name=date]")["type"]).to eq("date")
    end
  end
end
