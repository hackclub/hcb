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
      users: %w[access_level event_id locked q referral_program_id],
      # hcb_codes' dates come from the JS date-range picker (asserted below).
      hcb_codes: %w[has_receipt q],
    }.each do |action, expected|
      it "##{action}" do
        get action

        expect(response).to have_http_status(:ok)
        path = "/admin/#{action}"
        expect(form_fields("get", path)).to eq(expected.sort)
      end
    end

    it "hcb_codes still filters by start_date/end_date through the date-range picker" do
      get :hcb_codes, params: { start_date: "2025-12-01", end_date: "2025-12-31" }

      picker = page.at_css("[data-controller=date-range-picker]")
      expect(picker["data-date-range-picker-name-start-value"]).to eq("start_date")
      expect(picker["data-date-range-picker-name-end-value"]).to eq("end_date")
      expect(picker["data-date-range-picker-initial-start-value"]).to eq("2025-12-01")
      expect(picker["data-date-range-picker-initial-end-value"]).to eq("2025-12-31")
    end
  end

  describe "filters reflect the current search" do
    it "on the users table" do
      get :users, params: { q: "orpheus", access_level: "admin", locked: "1" }

      form = filter_form(users_admin_index_path)
      expect(form.at_css("input[name=q]")["value"]).to eq("orpheus")
      expect(form.at_css("select[name=access_level] option[selected]")["value"]).to eq("admin")
      expect(form.at_css("input[type=checkbox][name=locked]")["checked"]).to be_present
    end

    it "on the HCB codes table" do
      get :hcb_codes, params: { q: "HCB-000", has_receipt: "lost" }

      form = filter_form(hcb_codes_admin_index_path)
      expect(form.at_css("input[name=q]")["value"]).to eq("HCB-000")
      expect(form.at_css("select[name=has_receipt] option[selected]")["value"]).to eq("lost")
    end
  end

  describe "date range" do
    it "filters by the parsed range" do
      create(:hcb_code, code_type: ::TransactionGroupingEngine::Calculate::HcbCode::UNKNOWN_CODE, created_at: Time.zone.local(2025, 12, 15))
      create(:hcb_code, code_type: ::TransactionGroupingEngine::Calculate::HcbCode::UNKNOWN_CODE, created_at: Time.zone.local(2025, 11, 15))

      get :hcb_codes, params: { start_date: "2025-12-01", end_date: "2025-12-31" }

      dates = page.css("tbody tr td:first-child").map { |td| td.text.squish }
      expect(dates).to eq(["2025-12-15"])
    end

    it "drops a range with an unparseable date instead of showing it" do
      get :hcb_codes, params: { start_date: "nope", end_date: "2025-12-31" }

      expect(flash[:error]).to eq("Invalid date.")
      picker = page.at_css("[data-controller=date-range-picker]")
      expect(picker["data-date-range-picker-initial-start-value"]).to be_blank
      expect(picker["data-date-range-picker-initial-end-value"]).to be_blank
    end
  end

  describe "page size" do
    it "keeps the chosen page size when searching again" do
      get :users, params: { per: "50" }

      per = filter_form("/admin/users").css("input[type=hidden][name=per]")
      expect(per.map { |input| input["value"] }).to eq(["50"])
    end

    it "leaves the page size out until one is chosen" do
      get :users

      expect(filter_form("/admin/users").css("input[name=per]")).to be_empty
    end
  end

  describe "page position" do
    it "shows where you are in the results in the sticky footer, not the filter bar" do
      create_list(:user, 2)

      get :users

      expect(page.at_css(".table-footer").text.squish).to match(/Displaying/i)
      expect(page.at_css(".filter-form").text.squish).not_to match(/\d+–\d+ of \d+/)
      expect(page.css(".filter-form a[rel=next], .filter-form a[rel=prev]")).to be_empty
    end

    # Every index whose filter bar used to show the page position. A view still
    # passing `collection:` to admin/filters/actions fails its strict locals.
    %i[
      account_numbers ach applications bank_fees checks contracts disbursements
      donations emails employee_payments employees events google_workspaces
      hcb_codes increase_checks invoices ledger ledger_items paypal_transfers
      pending_ledger raw_transactions receipts recurring_donations reimbursements sponsors
      stripe_card_personalization_designs stripe_cards users wires wise_transfers
    ].each do |action|
      it "##{action} paginates in the table footer, not the filter bar" do
        get action

        expect(response).to have_http_status(:ok)
        expect(page.at_css(".table-footer")).to be_present
        expect(page.css(".filter-form a[rel=next], .filter-form a[rel=prev]")).to be_empty
      end
    end
  end

  describe "CSV exports" do
    def export_link
      page.css("a").find { |a| a["href"].to_s.include?(".csv") }
    end

    it "users: carries the active filters to the CSV, minus pagination" do
      get :users, params: { q: "orpheus", access_level: "admin", page: "2" }

      uri = URI.parse(export_link["href"])
      expect(uri.path).to eq("/admin/users.csv")
      query = Rack::Utils.parse_query(uri.query)
      expect(query).to include("q" => "orpheus", "access_level" => "admin")
      # The CSV ignores pagination, so dropping it changes nothing.
      expect(query).not_to have_key("page")
    end

    it "hcb codes: carries the active filters to the CSV" do
      get :hcb_codes, params: { has_receipt: "no", start_date: "2025-12-01" }

      uri = URI.parse(export_link["href"])
      expect(uri.path).to eq("/admin/hcb_codes.csv")
      expect(Rack::Utils.parse_query(uri.query)).to include("has_receipt" => "no", "start_date" => "2025-12-01")
    end

    it "the exported CSV matches the filtered rows" do
      create(:user, full_name: "Orpheus Dinosaur")
      create(:user, full_name: "Heidi Hakkuun")

      get :users, params: { q: "Orpheus" }
      get :users, params: Rack::Utils.parse_query(URI.parse(export_link["href"]).query), format: :csv

      expect(response.body).to include("Orpheus Dinosaur")
      expect(response.body).not_to include("Heidi Hakkuun")
    end
  end
end
