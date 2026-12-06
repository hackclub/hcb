# frozen_string_literal: true

# Each repayment now repays exactly one transaction, so its one allocation
# moves onto the repayment itself.
class MergeRepaymentAllocationsIntoRepayments < ActiveRecord::Migration[8.1]
  # Stop application processes and workers for this migration: old code reads
  # and writes repayment_allocations. The tables are small, and one transaction
  # keeps a failed run from leaving repayments half-moved.
  def migrate(direction)
    safety_assured { super }
  end

  def up
    split = select_value(<<~SQL)
      SELECT COUNT(*) FROM repayments
      WHERE (SELECT COUNT(*) FROM repayment_allocations WHERE repayment_id = repayments.id) <> 1
    SQL
    if split.to_i.positive?
      raise "#{split} repayments don't repay exactly one transaction; split them into one repayment per transaction first"
    end

    add_reference :repayments, :ledger_item, foreign_key: true
    add_column :repayments, :amount_cents, :integer
    add_column :repayments, :previous_categories, :jsonb, null: false, default: {}

    execute <<~SQL
      UPDATE repayments
      SET ledger_item_id = allocations.ledger_item_id,
          amount_cents = allocations.amount_cents,
          previous_categories = allocations.previous_categories
      FROM repayment_allocations allocations
      WHERE allocations.repayment_id = repayments.id
    SQL

    change_column_null :repayments, :ledger_item_id, false
    change_column_null :repayments, :amount_cents, false
    add_check_constraint :repayments, "amount_cents > 0", name: "repayments_positive_amount"

    drop_table :repayment_allocations
  end

  def down
    create_table :repayment_allocations do |t|
      t.references :repayment, null: false, foreign_key: true
      t.references :ledger_item, null: false, foreign_key: true
      t.integer :amount_cents, null: false
      t.jsonb :previous_categories, null: false, default: {}
      t.timestamps
    end
    add_index :repayment_allocations, [:repayment_id, :ledger_item_id], unique: true
    add_check_constraint :repayment_allocations, "amount_cents > 0", name: "repayment_allocations_positive_amount"

    execute <<~SQL
      INSERT INTO repayment_allocations (repayment_id, ledger_item_id, amount_cents, previous_categories, created_at, updated_at)
      SELECT id, ledger_item_id, amount_cents, previous_categories, created_at, updated_at FROM repayments
    SQL

    remove_check_constraint :repayments, name: "repayments_positive_amount"
    remove_column :repayments, :previous_categories
    remove_column :repayments, :amount_cents
    remove_reference :repayments, :ledger_item, foreign_key: true
  end

end
