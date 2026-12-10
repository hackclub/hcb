# frozen_string_literal: true

class AddLedgerToWiseTransfers < ActiveRecord::Migration[8.1]
  disable_ddl_transaction!

  def up
    add_reference :wise_transfers, :ledger, index: { algorithm: :concurrently, if_not_exists: true }, if_not_exists: true
    add_foreign_key :wise_transfers, :ledgers, validate: false, if_not_exists: true
    validate_foreign_key :wise_transfers, :ledgers
  end

  def down
    remove_reference :wise_transfers, :ledger, foreign_key: true, index: true
  end

end
