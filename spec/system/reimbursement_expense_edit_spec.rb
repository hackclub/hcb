# frozen_string_literal: true

require "rails_helper"

# Expense fields stay read-only until the expense is opened for editing. A live
# refresh of the report morphs in the server's HTML, which must keep them so.
RSpec.describe "Editing a reimbursement expense", type: :system do
  let(:user) { create(:user) }
  let(:event) { create(:event, organizers: [user]) }
  let(:report) { create(:reimbursement_report, user:, event:) }
  let!(:expense) { create(:reimbursement_expense, report:, memo: "Pizza", value: 5) }

  before { sign_in(user) }

  def editable_fields
    evaluate_script(<<~JS)
      Array.from(document.querySelectorAll("[data-expense-form-target~=field]"))
        .filter(field => !field.readOnly && !field.disabled)
        .map(field => field.name)
    JS
  end

  def live_refresh
    execute_script(<<~JS)
      window.notReloaded = true
      window.morphed = false
      document.addEventListener("turbo:morph", () => window.morphed = true, { once: true })
      Turbo.session.refresh(location.href)
    JS
    page.document.synchronize do
      raise Capybara::ExpectationNotMet, "page wasn't morphed" unless evaluate_script("window.morphed")
    end
    expect(evaluate_script("window.notReloaded")).to be(true)
  end

  it "keeps the fields read-only after a live refresh" do
    visit reimbursement_report_path(report)
    expect(page).to have_field("reimbursement_expense_memo_#{expense.id}", with: "Pizza", readonly: true)
    expect(editable_fields).to be_empty

    live_refresh
    expect(editable_fields).to be_empty

    find_field("reimbursement_expense_memo_#{expense.id}").double_click
    expect(editable_fields).to include("reimbursement_expense[memo]", "reimbursement_expense[description]")
  end

  it "keeps an expense that's open for editing open after a live refresh" do
    visit reimbursement_report_path(report)
    find_field("reimbursement_expense_memo_#{expense.id}").double_click
    fill_in "reimbursement_expense_memo_#{expense.id}", with: "Pizza and soda"

    live_refresh
    expect(editable_fields).to include("reimbursement_expense[memo]", "reimbursement_expense[description]")
    expect(page).to have_field("reimbursement_expense_memo_#{expense.id}", with: "Pizza and soda")
    expect(page).to have_text("Unsaved changes")
  end

  it "keeps a locked report's fields read-only after a live refresh" do
    visit reimbursement_report_path(report)
    report.update_columns(aasm_state: "reimbursement_requested")

    live_refresh
    expect(editable_fields).to be_empty

    find_field("reimbursement_expense_memo_#{expense.id}").double_click
    expect(editable_fields).to be_empty
  end
end
