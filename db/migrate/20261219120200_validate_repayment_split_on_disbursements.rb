# frozen_string_literal: true

class ValidateRepaymentSplitOnDisbursements < ActiveRecord::Migration[8.1]
  def change
    validate_foreign_key :disbursements, :repayment_splits
  end

end
