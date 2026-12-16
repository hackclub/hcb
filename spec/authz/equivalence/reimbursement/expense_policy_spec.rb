# frozen_string_literal: true

require "rails_helper"

RSpec.describe Reimbursement::ExpensePolicy, type: :policy do
  authz_equivalence do |event, user|
    other = create(:user)
    expense = lambda do |owner, state = "draft", org: event, **attrs|
      report = Reimbursement::Report.new(event: org, user: owner, aasm_state: state)
      Reimbursement::Expense.new(report:, **attrs).tap { it.association(:event).target = org }
    end
    records = {
      "someone else's draft"     => expense.call(other),
      "someone else's submitted" => expense.call(other, "submitted"),
      "someone else's fee"       => expense.call(other, type: "Reimbursement::Expense::Fee"),
      "someone else's, no org"   => expense.call(other, org: nil),
      "someone else's approved"  => expense.call(other, "reimbursement_approved"),
      "someone else's rejected"  => expense.call(other, "rejected"),
      # A report with no owner can't be saved, but `nil == nil` must not make
      # a signed-out visitor its creator in user_made_expense?.
      "nobody's draft"           => expense.call(nil),
      "nobody's submitted"       => expense.call(nil, "submitted"),
    }
    if user
      records["the persona's draft"] = expense.call(user)
      records["the persona's submitted"] = expense.call(user, "submitted")
      records["the persona's, no org"] = expense.call(user, org: nil)
      records["the persona's fee"] = expense.call(user, type: "Reimbursement::Expense::Fee")
      records["the persona's approved"] = expense.call(user, "reimbursement_approved")
      records["the persona's, no org, submitted"] = expense.call(user, "submitted", org: nil)
    end
    records
  end
end
