# frozen_string_literal: true

# Each repayment will repay exactly one transaction, so its one allocation is
# moving onto the repayment itself. This adds the columns, nullable so the
# previous release can keep inserting repayments without them.
# Maintenance::BackfillRepaymentRepaidLedgerItemsTask fills them in once this
# release is deployed; a later release makes them required and drops
# repayment_allocations.
# rubocop:disable Rails/BulkChangeTable -- each statement commits on its own (see disable_ddl_transaction!), and strong_migrations can't check inside change_table
class AddRepaidLedgerItemToRepayments < ActiveRecord::Migration[8.1]
  disable_ddl_transaction!

  # Each step commits on its own, so they're safe to re-run after a lock timeout.
  def up
    add_column :repayments, :ledger_item_id, :bigint, if_not_exists: true
    add_column :repayments, :amount_cents, :integer, if_not_exists: true
    add_column :repayments, :previous_categories, :jsonb, null: false, default: {}, if_not_exists: true

    add_index :repayments, :ledger_item_id, algorithm: :concurrently, if_not_exists: true

    add_foreign_key :repayments, :ledger_items, column: :ledger_item_id, validate: false, if_not_exists: true
    validate_foreign_key :repayments, :ledger_items, column: :ledger_item_id

    # NULL passes, so the previous release's inserts still do
    add_check_constraint :repayments, "amount_cents > 0", name: "repayments_positive_amount", validate: false, if_not_exists: true
    validate_check_constraint :repayments, name: "repayments_positive_amount"
  end

  def down
    remove_check_constraint :repayments, name: "repayments_positive_amount", if_exists: true
    remove_foreign_key :repayments, :ledger_items, column: :ledger_item_id, if_exists: true
    remove_index :repayments, :ledger_item_id, algorithm: :concurrently, if_exists: true
    remove_column :repayments, :previous_categories, if_exists: true
    remove_column :repayments, :amount_cents, if_exists: true
    remove_column :repayments, :ledger_item_id, if_exists: true
  end

end
# rubocop:enable Rails/BulkChangeTable
