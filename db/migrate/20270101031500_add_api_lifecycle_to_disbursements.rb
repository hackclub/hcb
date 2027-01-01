# frozen_string_literal: true

# When a transfer was scheduled or canceled, and who canceled it. `rejected`
# covers both a staff rejection and a cancellation, so only `canceled_at` tells
# them apart.
class AddApiLifecycleToDisbursements < ActiveRecord::Migration[8.1]
  disable_ddl_transaction!

  def change
    add_column :disbursements, :scheduled_at, :datetime
    add_column :disbursements, :canceled_at, :datetime
    add_column :disbursements, :canceled_by_id, :bigint
    add_foreign_key :disbursements, :users, column: :canceled_by_id, validate: false
    validate_foreign_key :disbursements, :users, column: :canceled_by_id

    # A concurrent build waits for older transactions to finish. Its lock
    # doesn't block reads or writes, so it can wait longer than the default lock
    # timeout instead of failing the deploy.
    reversible { |dir| dir.up { safety_assured { execute "SET lock_timeout = '2min'" } } }

    add_index :disbursements, :canceled_by_id, algorithm: :concurrently
    add_index :disbursements, [:source_event_id, :created_at, :id], algorithm: :concurrently
    add_index :disbursements, [:event_id, :created_at, :id], algorithm: :concurrently
  end

end
