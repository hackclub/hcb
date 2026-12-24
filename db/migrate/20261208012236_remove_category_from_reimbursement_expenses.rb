# frozen_string_literal: true

class RemoveCategoryFromReimbursementExpenses < ActiveRecord::Migration[8.1]
  def change
    # Expenses are categorized by transaction_category_slug since #15936. The
    # legacy accounting codes were moved over by a maintenance task, and
    # Reimbursement::Expense ignores the column.
    safety_assured do
      remove_column :reimbursement_expenses, :category, :integer
    end
  end

end
