# frozen_string_literal: true

# Repayments hold their one repaid transaction themselves now, and no release
# since they started being read from their own columns reads or writes
# allocations.
class DropRepaymentAllocations < ActiveRecord::Migration[8.1]
  def up
    drop_table :repayment_allocations
  end

  # Gives every repayment its allocation back, for a release that reads them.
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

    safety_assured do
      execute <<~SQL
        INSERT INTO repayment_allocations (repayment_id, ledger_item_id, amount_cents, previous_categories, created_at, updated_at)
        SELECT id, ledger_item_id, amount_cents, previous_categories, created_at, updated_at FROM repayments
      SQL
    end
  end

end
