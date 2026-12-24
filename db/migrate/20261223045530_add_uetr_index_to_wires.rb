# frozen_string_literal: true

# Staff look up a wire's tracking status by its UETR, the reference that
# follows an international wire between banks. Without an index, each lookup
# scans the table.
class AddUETRIndexToWires < ActiveRecord::Migration[8.1]
  disable_ddl_transaction!

  def up
    # A concurrent build waits for older transactions to finish. The build's
    # lock doesn't block reads or writes, so it can wait longer than the
    # default lock timeout instead of failing the deploy.
    safety_assured { execute "SET lock_timeout = '2min'" }

    # A failed concurrent build leaves an invalid index behind, which
    # `if_not_exists` would otherwise skip. Drop it so it's rebuilt.
    if index_exists?(:wires, :uetr, valid: false)
      remove_index :wires, :uetr, algorithm: :concurrently
    end

    # AdminController#wire_lookup, the staff wire tracking page
    add_index :wires, :uetr, algorithm: :concurrently, if_not_exists: true
  end

  def down
    remove_index :wires, :uetr, algorithm: :concurrently, if_exists: true
  end

end
