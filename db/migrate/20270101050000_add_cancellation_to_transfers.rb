# frozen_string_literal: true

# `rejected` covers both a staff rejection and a cancellation, so record when a
# transfer was canceled, and by whom, to tell them apart.
class AddCancellationToTransfers < ActiveRecord::Migration[8.1]
  disable_ddl_transaction!

  TABLES = %i[disbursements ach_transfers increase_checks wires wise_transfers].freeze

  def up
    TABLES.each do |table|
      add_column table, :canceled_at, :datetime, if_not_exists: true
      add_column table, :canceled_by_id, :bigint, if_not_exists: true
      add_foreign_key table, :users, column: :canceled_by_id, validate: false, if_not_exists: true
      validate_foreign_key table, :users, column: :canceled_by_id
    end

    # A concurrent build waits for older transactions to finish. Its lock
    # doesn't block reads or writes, so it can wait longer than the default lock
    # timeout instead of failing the deploy.
    safety_assured { execute "SET lock_timeout = '2min'" }

    TABLES.each do |table|
      # A failed concurrent build leaves an invalid index behind, which
      # `if_not_exists` would otherwise skip. Drop it so it's rebuilt.
      if index_exists?(table, :canceled_by_id, valid: false)
        remove_index table, :canceled_by_id, algorithm: :concurrently
      end

      add_index table, :canceled_by_id, algorithm: :concurrently, if_not_exists: true
    end
  end

  def down
    TABLES.each do |table|
      remove_column table, :canceled_by_id, if_exists: true
      remove_column table, :canceled_at, if_exists: true
    end
  end

end
