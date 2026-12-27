# frozen_string_literal: true

require "rails_helper"

# The move form keeps its submit button hidden until a report or organization is
# picked. The organization picker is a combobox, whose hidden field has to tell
# the herb state about the pick.
RSpec.describe "Moving a reimbursement expense", type: :system do
  let_it_be(:user) { create(:user) }
  let_it_be(:report_event) { create(:event, name: "Report Org", organizers: [user]) }
  let_it_be(:member_event) { create(:event, name: "Member Org", organizers: [user]) }
  let_it_be(:report) { create(:reimbursement_report, user:, event: report_event) }
  let_it_be(:expense) { create(:reimbursement_expense, report:, memo: "Pizza") }

  before { sign_in(user) }

  it "moves the expense to a new report on the organization picked" do
    visit reimbursement_report_path(report)
    execute_script("document.querySelector(\"[data-modal='move_#{expense.id}']\").click()")

    within("#move_#{expense.id}") do
      expect(page).to have_no_button("Update expense")

      fill_in "Create a new report", with: "Member"
      find("[role=option]", text: "Member Org").click

      click_on "Update expense"
    end

    expect(page).to have_no_current_path(reimbursement_report_path(report), wait: 10)
    expect(expense.reload.report).to have_attributes(event: member_event, user:)
    expect(expense.report).not_to eq(report)
  end
end
