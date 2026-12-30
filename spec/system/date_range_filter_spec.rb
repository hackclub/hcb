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

  it "keeps the filter menu and submit button inside a 320px viewport" do
    page.driver.resize(320, 844)
    visit event_reimbursements_path(event, q: "lunch")

    find("button[aria-label='Add filters']").click
    find(".filter-menu__tab", text: /Date created/i).click

    menu = find(".menu__content[style*='display: block']")
    menu_rect = menu.evaluate_script("this.getBoundingClientRect().toJSON()")
    submit_rect = menu.find_button("Filter").evaluate_script("this.getBoundingClientRect().toJSON()")

    expect(menu_rect["left"]).to be >= 0
    expect(menu_rect["right"]).to be <= 321
    expect(submit_rect["right"]).to be <= menu_rect["right"] + 1
  end
end
