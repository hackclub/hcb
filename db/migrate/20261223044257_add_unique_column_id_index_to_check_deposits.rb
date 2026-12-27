# frozen_string_literal: true

# Column's check deposit webhooks and transaction matching look a deposit up
# with `CheckDeposit.find_by(column_id:)`. Without an index, each lookup scans
# the whole table. Unique, as the model's validation already requires.
class AddUniqueColumnIdIndexToCheckDeposits < ActiveRecord::Migration[8.1]
  disable_ddl_transaction!

  def up
    # A concurrent build waits for older transactions to finish. The build's
    # lock doesn't block reads or writes, so it can wait longer than the
    # default lock timeout instead of failing the deploy.
    safety_assured { execute "SET lock_timeout = '2min'" }

    # A failed concurrent build leaves an invalid index behind, which
    # `if_not_exists` would otherwise skip. Drop it so it's rebuilt.
    if index_exists?(:check_deposits, :column_id, valid: false)
      remove_index :check_deposits, :column_id, algorithm: :concurrently
    end

    # Column's check deposit webhooks, CanonicalTransaction#linked_object and #linked_object_v2
    add_index :check_deposits, :column_id, unique: true, algorithm: :concurrently, if_not_exists: true
  end

  def down
    remove_index :check_deposits, :column_id, algorithm: :concurrently, if_exists: true
  end

end
