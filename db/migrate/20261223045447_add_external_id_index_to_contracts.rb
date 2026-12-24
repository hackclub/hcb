# frozen_string_literal: true

# DocuSeal webhooks find their contract by the submission ID stored in
# `external_id`. Without an index, each webhook scans the table.
class AddExternalIdIndexToContracts < ActiveRecord::Migration[8.1]
  disable_ddl_transaction!

  def up
    # A concurrent build waits for older transactions to finish. The build's
    # lock doesn't block reads or writes, so it can wait longer than the
    # default lock timeout instead of failing the deploy.
    safety_assured { execute "SET lock_timeout = '2min'" }

    # A failed concurrent build leaves an invalid index behind, which
    # `if_not_exists` would otherwise skip. Drop it so it's rebuilt.
    if index_exists?(:contracts, :external_id, valid: false)
      remove_index :contracts, :external_id, algorithm: :concurrently
    end

    # DocusealController#webhook
    add_index :contracts, :external_id, algorithm: :concurrently, if_not_exists: true
  end

  def down
    remove_index :contracts, :external_id, algorithm: :concurrently, if_exists: true
  end

end
