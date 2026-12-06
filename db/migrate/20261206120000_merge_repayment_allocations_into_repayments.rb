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

    change_table :repayments, bulk: true do |t|
      t.references :ledger_item, foreign_key: true
      t.integer :amount_cents
      t.jsonb :previous_categories, null: false, default: {}
    end

    execute <<~SQL
      UPDATE repayments
      SET ledger_item_id = allocations.ledger_item_id,
          amount_cents = allocations.amount_cents,
          previous_categories = allocations.previous_categories
      FROM repayment_allocations allocations
      WHERE allocations.repayment_id = repayments.id
    SQL

    change_table :repayments, bulk: true do |t|
      t.change_null :ledger_item_id, false
      t.change_null :amount_cents, false
      t.check_constraint "amount_cents > 0", name: "repayments_positive_amount"
    end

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

    change_table :repayments, bulk: true do |t|
      t.remove_check_constraint name: "repayments_positive_amount"
      t.remove :previous_categories, :amount_cents
      t.remove_references :ledger_item, foreign_key: true
    end
  end

end
