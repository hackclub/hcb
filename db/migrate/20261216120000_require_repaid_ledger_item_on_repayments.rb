# frozen_string_literal: true

# Since repayments started being read from their own columns, every release
# sets a repayment's repaid transaction and amount when it inserts it, and
# Maintenance::BackfillRepaymentRepaidLedgerItemsTask filled in the ones made
# before, so they can be required. Validating the check stops the deploy if
# any are still blank.
#
# A validated NOT NULL check lets SET NOT NULL skip its full scan under an
# ACCESS EXCLUSIVE lock; the check is then redundant and goes.
class RequireRepaidLedgerItemOnRepayments < ActiveRecord::Migration[8.1]
  disable_ddl_transaction!

  # Each step commits on its own, so they're safe to re-run after a lock timeout.
  def up
    [:ledger_item_id, :amount_cents].each do |column|
      name = "repayments_#{column}_null"
      add_check_constraint :repayments, "#{column} IS NOT NULL", name:, validate: false, if_not_exists: true
      validate_check_constraint(:repayments, name:)
      change_column_null :repayments, column, false
      remove_check_constraint :repayments, name:, if_exists: true
    end
  end

  # rubocop:disable Rails/BulkChangeTable -- each statement commits on its own (see disable_ddl_transaction!)
  def down
    change_column_null :repayments, :amount_cents, true
    change_column_null :repayments, :ledger_item_id, true
  end
  # rubocop:enable Rails/BulkChangeTable

end
