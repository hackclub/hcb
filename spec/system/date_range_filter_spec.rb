# frozen_string_literal: true

require "rails_helper"

# The date range picker in a filter menu (inline mode)
RSpec.describe "Date range filter", type: :system do
  let_it_be(:user) { create(:user) }
  let_it_be(:event) { create(:event) }

  before_all do
    create(:organizer_position, user:, event:, first_time: false)
  end

  before do
    sign_in(user)
    # A search shows the filters even with nothing to list
    visit event_reimbursements_path(event, q: "lunch")
  end

  it "filters by typed dates" do
    find("button[aria-label='Add filters']").click
    find(".filter-menu__tab", text: /Date created/i).click
    find("input[name=created_after]").fill_in(with: "2026-01-05")
    find("input[name=created_before]").fill_in(with: "2026-02-10")
    click_on "Filter"

    expect(page).to have_current_path(/created_before=2026-02-10/, wait: 10)
    expect(page).to have_current_path(/created_after=2026-01-05/)
    expect(page).to have_current_path(/q=lunch/)
  end

  it "doesn't clear a date that's mid-edit and briefly doesn't exist" do
    find("button[aria-label='Add filters']").click
    find(".filter-menu__tab", text: /Date created/i).click
    input = find("input[name=created_after]")
    input.fill_in(with: "2026-05-31")

    # Typing a 6 over the 5: June 31 until the day is fixed
    input.execute_script("this.value = '2026-06-31'; this.dispatchEvent(new Event('input', { bubbles: true }))")
    expect(input.value).to eq("2026-06-31")

    input.execute_script("this.value = '2026-06-30'; this.dispatchEvent(new Event('input', { bubbles: true }))")
    click_on "Filter"

    expect(page).to have_current_path(/created_after=2026-06-30/, wait: 10)
  end

  context "on a 320px wide phone" do
    before_all do
      # A pending invite redirects the transactions page
      event.organizer_position_invites.find_each(&:accept)
      # The transactions pages only show their filters once there's something to filter
      create(:canonical_event_mapping, event:, canonical_transaction: create(:canonical_transaction, amount_cents: 1_000))
    end

    before { page.driver.resize(320, 844) }

    def horizontal_edges(node)
      node.evaluate_script("(rect => [rect.left, rect.right])(this.getBoundingClientRect())")
    end

    # The menu is inside the screen, and the calendar and button are inside the menu
    def expect_date_tab_to_fit(submit:)
      menu = find(".menu__content[style*='display: block']")
      menu_left, menu_right = horizontal_edges(menu)
      expect(menu_left).to be >= 0
      expect(menu_right).to be <= 320

      [
        menu.find("button[aria-label='Previous month']"),
        menu.find("button[aria-label='Next month']"),
        menu.find_button(submit)
      ].each do |button|
        left, right = horizontal_edges(button)
        expect(left).to be >= menu_left
        expect(right).to be <= menu_right
      end
    end

    it "fits the reimbursements filter menu" do
      visit event_reimbursements_path(event, q: "lunch")
      find("button[aria-label='Add filters']").click
      find(".filter-menu__tab", text: /Date created/i).click

      expect_date_tab_to_fit(submit: "Filter")
    end

    it "fits the transactions filter menu" do
      visit event_transactions_path(event)
      find("button[aria-label='Add filter']").click
      click_on "Date"

      expect_date_tab_to_fit(submit: "Filter transactions")
    end

    it "fits the ledger filter menu" do
      visit event_ledger_path(event)
      find("button[aria-label='Add filter']").click
      click_on "Date"

      expect_date_tab_to_fit(submit: "Filter transactions")
    end
  end
end
