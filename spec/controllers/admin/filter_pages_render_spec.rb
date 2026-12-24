# frozen_string_literal: true

require "rails_helper"

# Smoke coverage for the shared admin filter bar (app/views/admin/filters/*).
# These pages have no other specs, so a render check is the cheapest guard
# against a mistyped partial local breaking an admin index. Index pages that
# need no setup are listed here too, filter bar or not.
RSpec.describe AdminController, type: :controller do
  include SessionSupport
  render_views

  filtered_actions = %i[
    events balances donations recurring_donations invoices sponsors reimbursements
    ach checks wires wise_transfers disbursements paypal_transfers increase_checks
    google_workspaces bank_fees account_numbers pending_ledger ledger ledger_items
    hcb_codes users emails employees employee_payments contracts applications
    raw_transactions stripe_cards stripe_card_personalization_designs
    bank_accounts hq_receipts raw_intrafi_transactions unknown_merchants receipts
  ].freeze

  let_it_be(:admin) { create(:user, :make_admin) }

  before { create_session(admin, verified: true) }

  # Pages without a filter bar that render with no setup.
  other_actions = %i[referral_programs negative_events active_teenagers_leaderboard new_teenagers_leaderboard].freeze

  # Rendered both ways: the old pages must keep working while the redesign is flagged.
  { "with the sidebar flag" => true, "without the sidebar flag" => false }.each do |context_name, sidebar|
    context context_name do
      before { Flipper.enable(Admin::SidebarLayout::FLAG, admin) if sidebar }

      (filtered_actions + other_actions).each do |action|
        it "renders ##{action}" do
          get action
          expect(response).to have_http_status(:ok)
        end
      end

      if sidebar
        it "renders the organization filters once, without the page content, when not given a block" do
          get :events

          html = Nokogiri::HTML(response.body)
          form = html.at_css("form.filter-form")
          expect(form.css(".filter-form__grid").size).to eq(1)
          expect(form.css("table")).to be_empty
          expect(form.at_css("select[name='transparent']")).to be_present
        end

        it "renders the search field without its default margin in the admin filter bars" do
          get :donations

          search = Nokogiri::HTML(response.body).at_css(".filter-form__search .input-group")
          expect(search["class"].split).not_to include("my-2")
        end
      end

      # A search without a date range submits both dates blank, as does every
      # bookmarked search from the old form.
      %i[hcb_codes ach checks wires wise_transfers disbursements].each do |action|
        it "renders ##{action} with blank dates" do
          get action, params: { start_date: "", end_date: "" }
          expect(response).to have_http_status(:ok)
        end

        it "renders ##{action} with an unparseable date" do
          get action, params: { start_date: "nope", end_date: "2026-01-01" }
          expect(response).to have_http_status(:ok)
          expect(flash[:error]).to eq("Invalid date.")
        end
      end
    end
  end

  describe "#hcb_codes with the sidebar flag" do
    before { Flipper.enable(Admin::SidebarLayout::FLAG, admin) }

    it "titles each row's popover with its memo, without summing the code's transactions" do
      hcb_code = create(:canonical_transaction, memo: "Pizza for the hackathon").local_hcb_code
      expect_any_instance_of(HcbCode).not_to receive(:pretty_title)

      get :hcb_codes

      link = Nokogiri::HTML(response.body).at_css("a[data-popover-src][href='#{hcb_code_path(hcb_code)}']")
      expect(link["data-popover-title"]).to eq(hcb_code.memo)
    end

    it "renders with an error instead of raising on dates it can't parse" do
      get :hcb_codes, params: { start_date: "foo", end_date: "2025-13-45" }

      expect(response).to have_http_status(:ok)
      expect(flash.now[:error]).to eq("Invalid date.")
    end
  end
end

[
  Admin::PaymentsController,
  Admin::TaxFormsController,
  Admin::LegalEntitiesController,
  Admin::PayrollPositionsController,
  Admin::W9sController,
].each do |controller_class|
  RSpec.describe controller_class, type: :controller do
    include SessionSupport
    render_views

    [true, false].each do |sidebar|
      it "renders #index #{sidebar ? "with" : "without"} the sidebar flag" do
        admin = create(:user, :make_admin)
        Flipper.enable(Admin::SidebarLayout::FLAG, admin) if sidebar
        create_session(admin, verified: true)
        get :index
        expect(response).to have_http_status(:ok)
      end
    end
  end
end
