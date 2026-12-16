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
      account_numbers: %w[account_number_type event_id q],
      ach: %w[event_id exclude_reimbursements pending q],
      bank_fees: %w[event_id],
      checks: %w[event_id in_transit q],
      disbursements: %w[event_id pending processing q reviewing],
      donations: %w[deposited event_id failed in_transit ip_address missing_fee_reimbursement missing_payout q user_agent],
      increase_checks: %w[exclude_reimbursements],
      invoices: %w[event_id missing_fee_reimbursement missing_payout number open paid past_due q voided],
      paypal_transfers: %w[event_id q],
      receipts: %w[q user_id],
      recurring_donations: %w[active canceled event_id],
      reimbursements: %w[event_id failed pending q],
      sponsors: %w[event_id open q],
      stripe_card_personalization_designs: %w[event_id pending q unlisted],
      stripe_cards: %w[q],
      wire_lookup: %w[uetr],
      wires: %w[event_id exclude_reimbursements q],
      wise_transfers: %w[event_id exclude_reimbursements q status],
    }.each do |action, expected|
      it "##{action}" do
        get action

        expect(response).to have_http_status(:ok)
        path = "/admin/#{action}"
        expect(form_fields("get", path)).to eq(expected.sort)
      end
    end

    it "no longer leaks `controller`/`action` into filter URLs" do
      get :ach

      fields = filter_form(ach_admin_index_path).css("input:not([disabled])").map { |i| i["name"] }
      expect(fields).not_to include("controller", "action")
    end

    it "keeps the picker's carried-over params out of the filter form's own submission" do
      get :ach, params: { q: "venue", pending: "1" }

      carried = page.css("[data-controller=menu]:has([data-controller=date-range-picker]) input[type=hidden]")
      expect(carried.map { |i| i["name"] }).to include("q", "pending")
      # Disabled, so they don't submit alongside (and clobber) the real fields.
      expect(carried).to all(satisfy { |i| i["disabled"].present? })
      expect(carried.map { |i| i["name"] }).not_to include("page", "controller", "action", "start_date", "end_date")
    end

    it "the date-range picker still filters the CSV-able pages by date" do
      %i[ach checks disbursements wires wise_transfers].each do |action|
        get action
        expect(page.at_css("[data-controller=date-range-picker]")).to be_present, "#{action} lost its date filter"
      end
    end
  end

  describe "row popovers" do
    # Each row's popover needs its HcbCode. The action loads the page's in one
    # query, so the popover helper shouldn't query per row. (The table's other
    # per-row lookups, like `pending_expired?`, predate the redesign.)
    it "#disbursements doesn't look up an HCB code per row" do
      create_list(:disbursement, 3).each { |disbursement| HcbCode.find_or_create_by!(hcb_code: disbursement.outgoing_hcb_code) }
      helper_queries = 0
      counter = lambda do |*, payload|
        helper_queries += 1 if payload[:sql].include?('FROM "hcb_codes"') && caller.any? { |line| line.include?("app/helpers/popover_helper.rb") }
      end

      ActiveSupport::Notifications.subscribed(counter, "sql.active_record") { get :disbursements }

      expect(page.css("a[href^='/disbursements/'][data-popover-src]").size).to eq(3)
      expect(helper_queries).to eq(0)
    end
  end

  it "#account_numbers still lists an account number whose organization was deleted" do
    event = create(:event, name: "Gone Club")
    allow(ColumnService).to receive(:post).and_return({ "id" => "acno_1", "account_number" => "123456789012", "routing_number" => "121145349", "bic" => "CLNOUS66" })
    Column::AccountNumber.create!(event:)
    event.destroy!

    get :account_numbers

    expect(page.at_css("table tbody tr").text).to include("Gone Club", "(deleted)")
  end

  it "#stripe_card_personalization_designs puts \"New design\" in the page actions" do
    get :stripe_card_personalization_designs

    link = page.at_css("a[href='#{stripe_card_personalization_design_new_admin_index_path}']")
    expect(link.text.squish).to eq("New design")
    expect(link.ancestors("h2")).to be_empty
  end

  describe "pages without a filter form" do
    it "#fee_revenues" do
      create(:ledger_item, linked_object: create(:fee_revenue))

      get :fee_revenues

      expect(response).to have_http_status(:ok)
      expect(page.at_css("table tbody tr")).to be_present
    end
  end

  describe "creation forms submit the params the controller reads" do
    it "card design upload is still multipart with the same params" do
      get :stripe_card_personalization_design_new

      form = page.css("form").find { |f| f["action"] == stripe_card_personalization_design_create_admin_index_path }
      expect(form["enctype"]).to eq("multipart/form-data")
      expect(form_fields("post", stripe_card_personalization_design_create_admin_index_path)).to eq(%w[color logo name])
    end
  end
end

RSpec.describe Admin::CheckDepositsController, type: :controller do
  include SessionSupport
  include AdminUiParityHelpers
  render_views

  let(:check_deposit) do
    CheckDeposit.create!(
      event: create(:event),
      created_by: create(:user),
      amount_cents: 25_00,
      front: { io: file_fixture("receipt.png").open, filename: "front.png", content_type: "image/png" },
      back: { io: file_fixture("receipt.png").open, filename: "back.png", content_type: "image/png" }
    ).tap { |deposit| deposit.update!(status: :manual_submission_required) }
  end

  before do
    admin = create(:user, :make_admin)
    Flipper.enable(Admin::SidebarLayout::FLAG, admin)
    create_session(admin, verified: true)
  end

  it "#index links a deposit awaiting manual submission to its process page" do
    check_deposit

    get :index

    expect(response).to have_http_status(:ok)
    expect(page.at_css("a[href='#{admin_check_deposit_path(check_deposit)}']").text).to eq("Process")
  end

  it "#show submits and rejects with the params the controller reads" do
    get :show, params: { id: check_deposit.id }

    expect(response).to have_http_status(:ok)
    expect(form_fields("post", submit_admin_check_deposit_path(check_deposit.id))).to eq(%w[column_id])
    expect(form_fields("post", reject_admin_check_deposit_path(check_deposit.id))).to eq(%w[reason])
  end
end
