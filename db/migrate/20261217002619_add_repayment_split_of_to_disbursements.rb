# frozen_string_literal: true

class AddRepaymentSplitOfToDisbursements < ActiveRecord::Migration[8.1]
  disable_ddl_transaction!

  # Each step commits on its own, so they're safe to re-run after a lock timeout.
  def up
    add_reference :disbursements, :repayment_split_of, index: { algorithm: :concurrently, if_not_exists: true }, if_not_exists: true

    add_foreign_key :disbursements, :disbursements, column: :repayment_split_of_id, validate: false, if_not_exists: true
    validate_foreign_key :disbursements, :disbursements, column: :repayment_split_of_id
  end

  def down
    remove_reference :disbursements, :repayment_split_of, foreign_key: { to_table: :disbursements }, index: true
  end

end
