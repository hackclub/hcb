# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Moving a reimbursement expense", type: :system do
  let(:user) { create(:user, phone_number: "+18556254225") }
  let(:event) { create(:event, name: "Current Club", organizers: [user]) }
  let!(:destination) { create(:event, name: "Robotics Club", organizers: [user]) }
  let(:report) { create(:reimbursement_report, user:, event:) }
  let!(:expense) { create(:reimbursement_expense, report:, memo: "Soldering iron", amount_cents: 1_500) }

  it "moves an expense into a new report in an organization picked from the combobox" do
    sign_in(user)
    visit reimbursement_report_path(report)

    execute_script("document.querySelector('[data-modal=\"move_#{expense.id}\"]').click()")
    within("#move_#{expense.id}") do
      expect(page).to have_no_button("Update expense")

      picker = find("#reimbursement_expense_event_id_#{expense.id}")
      picker.fill_in(with: "robo")
      expect(page).to have_css("[role=option].combobox__option--navigated", text: "Robotics Club")
      picker.send_keys(:enter)

      click_on "Update expense"
    end

    expect(page).to have_text("Expense successfully updated")
    expect(expense.reload.report.event).to eq(destination)
    expect(expense.report).not_to eq(report)
  end
end
