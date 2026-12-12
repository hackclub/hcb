# frozen_string_literal: true

class AddLedgerToAchTransfers < ActiveRecord::Migration[8.1]
  disable_ddl_transaction!

  def up
    add_reference :ach_transfers, :ledger, index: { algorithm: :concurrently, if_not_exists: true }, if_not_exists: true
    add_foreign_key :ach_transfers, :ledgers, validate: false, if_not_exists: true
    validate_foreign_key :ach_transfers, :ledgers
  end

  def down
    remove_reference :ach_transfers, :ledger, foreign_key: true, index: true
  end

end
