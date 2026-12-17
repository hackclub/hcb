# frozen_string_literal: true

FactoryBot.define do
  factory :reimbursement_expense, class: "Reimbursement::Expense" do
    # Build the STI subclass when `type:` is given, as ActiveRecord's `new` does,
    # so a fee answers like Reimbursement::Expense::Fee rather than a plain expense.
    initialize_with { Reimbursement::Expense.new(attributes) }
    association :report, factory: :reimbursement_report
    value { 10.00 }
    description { "Test expense" }
  end
end
