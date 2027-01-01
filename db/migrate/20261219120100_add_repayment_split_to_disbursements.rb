# frozen_string_literal: true

class AddRepaymentSplitToDisbursements < ActiveRecord::Migration[8.1]
  disable_ddl_transaction!

  def change
    add_reference :disbursements, :repayment_split, index: { algorithm: :concurrently }
    add_foreign_key :disbursements, :repayment_splits, validate: false
  end

end
