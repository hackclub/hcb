# frozen_string_literal: true

require "rails_helper"

RSpec.describe Admin::SidebarNav do
  describe "#home" do
    let(:helpers) { Rails.application.routes.url_helpers }

    it "links to the homepage" do
      home = described_class.new(page_title: "").home

      expect([home.name, home.path, home.icon]).to eq(["Home", helpers.home_admin_index_path, "home"])
    end

    it "is current on the homepage, at either of its paths" do
      ["/admin", "/admin/", "/admin/home"].each do |current_path|
        expect(described_class.new(page_title: nil, current_path:).home).to be_active
      end
    end

    it "isn't current on other pages" do
      expect(described_class.new(page_title: "Organizations", current_path: helpers.events_admin_index_path).home).not_to be_active
      expect(described_class.new(page_title: "").home).not_to be_active
    end
  end

  describe "#sections" do
    it "returns a list of sections" do
      instance = described_class.new(page_title: "")

      expect(instance.sections).to be_a(Array)
      expect(instance.sections).to all(be_a(described_class::Section))
    end

    it "marks the appropriate section and item as active" do
      instance = described_class.new(page_title: "Donations")

      active_section = instance.sections.filter(&:active?).sole
      expect(instance.active_section).to eq(active_section)
      expect(active_section.name).to eq("Incoming")

      active_item = instance.sections.flat_map(&:items).filter(&:active?).sole
      expect(active_item.name).to eq("Donations")
    end

    it "performs basic normalization when finding the active item and section" do
      instance = described_class.new(page_title: "  donations")

      expect(instance.active_section.items.find(&:active?).name).to eq("Donations")
    end

    it "links every spending list, including PayPal transfers" do
      instance = described_class.new(page_title: "")
      paths = instance.sections.flat_map(&:items).map(&:path)

      expect(paths).to include(Rails.application.routes.url_helpers.paypal_transfers_admin_index_path)
    end

    it "counts unmapped ledger items on the Ledger Items item" do
      create(:ledger_item)
      create(:ledger_item, :with_primary_ledger)

      instance = described_class.new(page_title: "")
      item = instance.sections.flat_map(&:items).find { |i| i.name == "Ledger Items" }

      expect(item.count).to eq(1)
    end
  end

  describe "#resources" do
    it "lists the static links with their icons" do
      instance = described_class.new(page_title: "")
      helpers = Rails.application.routes.url_helpers

      expected = [
        ["Feature Flags", helpers.flipper_path, "flag"],
        ["Receipts", helpers.my_inbox_path, "receipt"]
      ]

      expect(instance.resources.map { |item| [item.name, item.path, item.icon] }).to eq(expected)
      expect(instance.resources).to all(have_attributes(task_count?: false))
    end
  end

  describe described_class::Section do
    describe "#task_sum" do
      it "returns the sum of task counts, ignoring items without a count" do
        instance = described_class.new(
          name: "Dinosaurs",
          items: [
            Admin::Nav::Item.new(name: "Orpheus", path: "/", count: ->{ 11 }),
            Admin::Nav::Item.new(name: "Littlefoot", path: "/", count: ->{ 22 }),
            Admin::Nav::Item.new(name: "Barney", path: "/")
          ]
        )

        expect(instance.task_sum).to eq(33)
      end

      it "returns zero when no items have task counts" do
        instance = described_class.new(
          name: "Dinosaurs",
          items: [
            Admin::Nav::Item.new(name: "Barney", path: "/")
          ]
        )

        expect(instance.task_sum).to eq(0)
      end
    end
  end

  describe "coverage" do
    # Every admin page should be reachable from the sidebar. Flipper
    # lives in the layout's "Resources" section (see spec/controllers/admin/layout_spec.rb).
    let(:destinations) do
      %w[
        /admin/account_numbers /admin/ach /admin/active_teenagers_leaderboard /admin/applications
        /admin/balances /admin/bank_accounts /admin/bank_fees /admin/check_deposits /admin/column_statements
        /admin/contracts /admin/disbursements /admin/donations /admin/emails /admin/event_groups /admin/events
        /admin/fee_revenues /admin/google_workspaces /admin/hcb_codes /admin/increase_checks /admin/invoices
        /admin/ledger /admin/ledger_audits /admin/ledger_items /admin/legal_entities
        /admin/new_teenagers_leaderboard /admin/payments /admin/payroll_positions /admin/pending_ledger
        /admin/raw_intrafi_transactions /admin/raw_transactions /admin/recurring_donations
        /admin/referral_programs /admin/reimbursements /admin/sponsors
        /admin/stripe_card_personalization_designs /admin/stripe_cards /admin/tax1099_imports/new
        /admin/tax_forms /admin/unknown_merchants /admin/users /admin/wire_lookup /admin/wires
        /admin/wise_transfers /documents /organizer_position_deletion_requests
      ]
    end

    it "reaches every admin page" do
      paths = described_class.new(page_title: nil).sections.flat_map(&:items).map(&:path)

      expect(paths).to include(*destinations)
    end

    it "doesn't list a page twice" do
      paths = described_class.new(page_title: nil).sections.flat_map(&:items).map(&:path)

      expect(paths).to eq(paths.uniq)
    end

    it "shows task counts on the queues, but not on Wire Lookup" do
      nav = described_class.new(page_title: nil)
      counted = nav.sections.flat_map(&:items).select(&:task_count?).map(&:name)

      expect(counted).not_to include("Wire Lookup")
      expect(counted).to include("ACH Transfers", "Wires", "Checks")
    end

    it "highlights leaderboards by their full page title" do
      %w[Active New].each do |kind|
        nav = described_class.new(page_title: "#{kind} Teenagers Leaderboard")

        expect(nav.active_section&.name).to eq("Leaderboards")
        expect(nav.sections.flat_map(&:items).select(&:active?).map(&:name)).to eq(["#{kind} Teenagers"])
      end
    end
  end
end
