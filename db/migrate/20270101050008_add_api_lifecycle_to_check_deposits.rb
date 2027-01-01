# frozen_string_literal: true

# Records when a check deposit is sent to the bank and how it ended.
# `failed_at` is for a deposit rejected after it was sent, `rejected_at` for one
# rejected before.
class AddApiLifecycleToCheckDeposits < ActiveRecord::Migration[8.1]
  disable_ddl_transaction!

  def up
    add_column :check_deposits, :sent_at, :datetime, if_not_exists: true
    add_column :check_deposits, :completed_at, :datetime, if_not_exists: true
    add_column :check_deposits, :rejected_at, :datetime, if_not_exists: true
    add_column :check_deposits, :failed_at, :datetime, if_not_exists: true
    add_column :check_deposits, :returned_at, :datetime, if_not_exists: true

    # A concurrent build waits for older transactions to finish. The build's
    # lock doesn't block reads or writes, so it can wait longer than the
    # default lock timeout instead of failing the deploy.
    safety_assured { execute "SET lock_timeout = '2min'" }

    # A failed concurrent build leaves an invalid index behind, which
    # `if_not_exists` would otherwise skip. Drop it so it's rebuilt.
    remove_index :check_deposits, [:event_id, :created_at, :id], algorithm: :concurrently if index_exists?(:check_deposits, [:event_id, :created_at, :id], valid: false)

    # An organization's list, newest first
    add_index :check_deposits, [:event_id, :created_at, :id], algorithm: :concurrently, if_not_exists: true
  end

  def down
    remove_index :check_deposits, [:event_id, :created_at, :id], algorithm: :concurrently, if_exists: true

    remove_column :check_deposits, :returned_at, :datetime, if_exists: true
    remove_column :check_deposits, :failed_at, :datetime, if_exists: true
    remove_column :check_deposits, :rejected_at, :datetime, if_exists: true
    remove_column :check_deposits, :completed_at, :datetime, if_exists: true
    remove_column :check_deposits, :sent_at, :datetime, if_exists: true
  end

end
