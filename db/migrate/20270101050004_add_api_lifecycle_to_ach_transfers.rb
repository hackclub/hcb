# frozen_string_literal: true

# When an ACH transfer entered each state, why it was returned, and who
# canceled it. `approved_at` and `rejected_at` already exist.
class AddApiLifecycleToAchTransfers < ActiveRecord::Migration[8.1]
  disable_ddl_transaction!

  def change
    add_column :ach_transfers, :scheduled_at, :datetime
    add_column :ach_transfers, :in_transit_at, :datetime
    add_column :ach_transfers, :deposited_at, :datetime
    add_column :ach_transfers, :failed_at, :datetime
    add_column :ach_transfers, :returned_at, :datetime
    add_column :ach_transfers, :return_reason, :text
    add_column :ach_transfers, :resent_at, :datetime
    add_column :ach_transfers, :canceled_at, :datetime
    add_column :ach_transfers, :canceled_by_id, :bigint
    add_foreign_key :ach_transfers, :users, column: :canceled_by_id, validate: false
    validate_foreign_key :ach_transfers, :users, column: :canceled_by_id

    # A concurrent build waits for older transactions to finish. Its lock
    # doesn't block reads or writes, so it can wait longer than the default lock
    # timeout instead of failing the deploy.
    reversible { |dir| dir.up { safety_assured { execute "SET lock_timeout = '2min'" } } }

    add_index :ach_transfers, :canceled_by_id, algorithm: :concurrently
    add_index :ach_transfers, [:event_id, :created_at, :id], algorithm: :concurrently
  end

end
