# frozen_string_literal: true

# When a check reached each stage. Its stage comes from `aasm_state` and the
# provider's status together (see IncreaseCheck.lifecycle_timestamp).
# `approved_at` already exists.
class AddApiLifecycleToIncreaseChecks < ActiveRecord::Migration[8.1]
  disable_ddl_transaction!

  def change
    add_column :increase_checks, :sent_at, :datetime
    add_column :increase_checks, :completed_at, :datetime
    add_column :increase_checks, :rejected_at, :datetime
    add_column :increase_checks, :failed_at, :datetime
    add_column :increase_checks, :returned_at, :datetime
    add_column :increase_checks, :canceled_at, :datetime
    add_column :increase_checks, :canceled_by_id, :bigint
    add_foreign_key :increase_checks, :users, column: :canceled_by_id, validate: false
    validate_foreign_key :increase_checks, :users, column: :canceled_by_id

    # A concurrent build waits for older transactions to finish. Its lock
    # doesn't block reads or writes, so it can wait longer than the default lock
    # timeout instead of failing the deploy.
    reversible { |dir| dir.up { safety_assured { execute "SET lock_timeout = '2min'" } } }

    add_index :increase_checks, :canceled_by_id, algorithm: :concurrently
    add_index :increase_checks, [:event_id, :created_at, :id], algorithm: :concurrently
  end

end
