# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Admin filter bar date range", type: :system do
  let_it_be(:user) { create(:user, :make_admin) }

  before do
    sign_in(user)
  end

  it "submits dates typed into the menu with the filter bar's Search button" do
    visit "/admin/hcb_codes"
    click_on "Date"

    # The menu shows a copy of the picker outside the form
    find("input[name=start_date]", visible: true).fill_in(with: "2026-11-01")
    find("input[name=end_date]", visible: true).fill_in(with: "2026-11-30")
    find("body").send_keys(:escape)

    page.execute_script("document.querySelector('form.filter-form button[type=submit]').click()")

    expect(page).to have_current_path(/start_date=2026-11-01/)
    expect(page).to have_current_path(/end_date=2026-11-30/)
  end

  it "keeps the other filters when the menu's own Filter button is used" do
    visit "/admin/ach?q=venue&pending=1"
    click_on "Date"

    find("input[name=start_date]", visible: true).fill_in(with: "2026-11-01")
    find("input[name=end_date]", visible: true).fill_in(with: "2026-11-30")
    click_on "Filter", exact: true

    expect(page).to have_current_path(/start_date=2026-11-01/)
    expect(page).to have_current_path(/q=venue/)
    expect(page).to have_current_path(/pending=1/)
  end
end
