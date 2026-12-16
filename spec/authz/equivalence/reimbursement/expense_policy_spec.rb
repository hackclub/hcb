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
    }
    if user
      records["the persona's draft"] = expense.call(user)
      records["the persona's submitted"] = expense.call(user, "submitted")
      records["the persona's, no org"] = expense.call(user, org: nil)
    end
    records
  end
end
