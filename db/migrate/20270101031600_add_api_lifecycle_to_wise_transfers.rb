# frozen_string_literal: true

# Records when a Wise transfer deposits, is rejected or fails, and who canceled
# it. `approved_at` and `sent_at` already exist.
#
# `wise_quote_id` has no foreign key yet, because there is no quotes table yet.
class AddApiLifecycleToWiseTransfers < ActiveRecord::Migration[8.1]
  disable_ddl_transaction!

  def up
    add_column :wise_transfers, :deposited_at, :datetime, if_not_exists: true
    add_column :wise_transfers, :rejected_at, :datetime, if_not_exists: true
    add_column :wise_transfers, :failed_at, :datetime, if_not_exists: true
    add_column :wise_transfers, :canceled_at, :datetime, if_not_exists: true
    add_column :wise_transfers, :canceled_by_id, :bigint, if_not_exists: true
    add_column :wise_transfers, :wise_quote_id, :bigint, if_not_exists: true

    add_foreign_key :wise_transfers, :users, column: :canceled_by_id, validate: false, if_not_exists: true
    validate_foreign_key :wise_transfers, :users, column: :canceled_by_id

    # A concurrent build waits for older transactions to finish. The build's
    # lock doesn't block reads or writes, so it can wait longer than the
    # default lock timeout instead of failing the deploy.
    safety_assured { execute "SET lock_timeout = '2min'" }

    # A failed concurrent build leaves an invalid index behind, which
    # `if_not_exists` would otherwise skip. Drop it so it's rebuilt.
    remove_index :wise_transfers, :canceled_by_id, algorithm: :concurrently if index_exists?(:wise_transfers, :canceled_by_id, valid: false)
    remove_index :wise_transfers, [:event_id, :created_at, :id], algorithm: :concurrently if index_exists?(:wise_transfers, [:event_id, :created_at, :id], valid: false)

    add_index :wise_transfers, :canceled_by_id, algorithm: :concurrently, if_not_exists: true
    # An organization's list, newest first
    add_index :wise_transfers, [:event_id, :created_at, :id], algorithm: :concurrently, if_not_exists: true
  end

  def down
    remove_index :wise_transfers, [:event_id, :created_at, :id], algorithm: :concurrently, if_exists: true
    remove_index :wise_transfers, :canceled_by_id, algorithm: :concurrently, if_exists: true
    remove_foreign_key :wise_transfers, :users, column: :canceled_by_id, if_exists: true

    remove_column :wise_transfers, :wise_quote_id, :bigint, if_exists: true
    remove_column :wise_transfers, :canceled_by_id, :bigint, if_exists: true
    remove_column :wise_transfers, :canceled_at, :datetime, if_exists: true
    remove_column :wise_transfers, :failed_at, :datetime, if_exists: true
    remove_column :wise_transfers, :rejected_at, :datetime, if_exists: true
    remove_column :wise_transfers, :deposited_at, :datetime, if_exists: true
  end

end
