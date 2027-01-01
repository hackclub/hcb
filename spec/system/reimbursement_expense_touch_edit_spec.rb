# frozen_string_literal: true

require "rails_helper"

# On touch devices without hover, the per-expense Edit button is hidden and
# tapping any disabled field (including a disabled <select>) enters edit mode
# and reveals a bottom Save button.
RSpec.describe "Editing a reimbursement expense on touch devices", type: :system do
  let_it_be(:user) { create(:user) }
  let_it_be(:event) { create(:event, :with_positive_balance, organizers: [user]) }
  let!(:report) { create(:reimbursement_report, event:, user:, aasm_state: "draft") }
  let!(:expense) { create(:reimbursement_expense, report:, memo: "Flight snack", value: 14.50, transaction_category_slug: nil) }

  before { sign_in(user) }

  after do
    page.driver.browser.page.command("Emulation.setTouchEmulationEnabled", enabled: false)
    page.driver.browser.page.command("Emulation.clearDeviceMetricsOverride")
  rescue
    nil
  end

  it "enters edit mode when tapping a disabled Category select and saves via the bottom Save button" do
    page.driver.resize(390, 844)
    page.driver.browser.page.command(
      "Emulation.setDeviceMetricsOverride",
      width: 390, height: 844, deviceScaleFactor: 2, mobile: true
    )
    page.driver.browser.page.command("Emulation.setTouchEmulationEnabled", enabled: true, maxTouchPoints: 5)

    visit reimbursement_report_path(report)

    category_select = find("select[name='reimbursement_expense[transaction_category_slug]']")
    expect(category_select).to be_disabled

    category_select.execute_script("this.scrollIntoView({ block: 'center' })")
    rect = category_select.evaluate_script("this.getBoundingClientRect().toJSON()")
    cx = rect["left"] + rect["width"] / 2
    cy = rect["top"] + rect["height"] / 2
    execute_script("document.elementFromPoint(#{cx}, #{cy}).click()")

    expect(page).to have_select("Category", disabled: false)
    select "Travel", from: "Category"

    save_btn = find("button[data-expense-form-target='saveButton']", text: "Save")
    save_btn.execute_script("this.scrollIntoView({ block: 'center' })")
    save_btn.click

    expect(page).to have_no_text("Unsaved changes")
    expect(expense.reload.transaction_category_slug).to eq("travel")
  end
end
