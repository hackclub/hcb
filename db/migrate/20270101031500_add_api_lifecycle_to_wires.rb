# frozen_string_literal: true

# Records when a wire deposits, is rejected or fails, and who canceled it.
# `approved_at` already exists.
#
# `usd_amount_cents_estimate` keeps the exchange rate used when a wire in another
# currency was created, so its USD amount doesn't need a live rate later.
class AddApiLifecycleToWires < ActiveRecord::Migration[8.1]
  disable_ddl_transaction!

  def up
    add_column :wires, :deposited_at, :datetime, if_not_exists: true
    add_column :wires, :rejected_at, :datetime, if_not_exists: true
    add_column :wires, :failed_at, :datetime, if_not_exists: true
    add_column :wires, :canceled_at, :datetime, if_not_exists: true
    add_column :wires, :canceled_by_id, :bigint, if_not_exists: true
    add_column :wires, :usd_amount_cents_estimate, :integer, if_not_exists: true

    add_foreign_key :wires, :users, column: :canceled_by_id, validate: false, if_not_exists: true
    validate_foreign_key :wires, :users, column: :canceled_by_id

    # A concurrent build waits for older transactions to finish. The build's
    # lock doesn't block reads or writes, so it can wait longer than the
    # default lock timeout instead of failing the deploy.
    safety_assured { execute "SET lock_timeout = '2min'" }

    # A failed concurrent build leaves an invalid index behind, which
    # `if_not_exists` would otherwise skip. Drop it so it's rebuilt.
    remove_index :wires, :canceled_by_id, algorithm: :concurrently if index_exists?(:wires, :canceled_by_id, valid: false)
    remove_index :wires, [:event_id, :created_at, :id], algorithm: :concurrently if index_exists?(:wires, [:event_id, :created_at, :id], valid: false)

    add_index :wires, :canceled_by_id, algorithm: :concurrently, if_not_exists: true
    # An organization's list, newest first
    add_index :wires, [:event_id, :created_at, :id], algorithm: :concurrently, if_not_exists: true
  end

  def down
    remove_index :wires, [:event_id, :created_at, :id], algorithm: :concurrently, if_exists: true
    remove_index :wires, :canceled_by_id, algorithm: :concurrently, if_exists: true
    remove_foreign_key :wires, :users, column: :canceled_by_id, if_exists: true

    remove_column :wires, :usd_amount_cents_estimate, :integer, if_exists: true
    remove_column :wires, :canceled_by_id, :bigint, if_exists: true
    remove_column :wires, :canceled_at, :datetime, if_exists: true
    remove_column :wires, :failed_at, :datetime, if_exists: true
    remove_column :wires, :rejected_at, :datetime, if_exists: true
    remove_column :wires, :deposited_at, :datetime, if_exists: true
  end

end
