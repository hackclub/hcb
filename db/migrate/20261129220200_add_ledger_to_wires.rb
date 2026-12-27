# frozen_string_literal: true

class AddLedgerToWires < ActiveRecord::Migration[8.1]
  disable_ddl_transaction!

  def up
    add_reference :wires, :ledger, index: { algorithm: :concurrently, if_not_exists: true }, if_not_exists: true
    add_foreign_key :wires, :ledgers, validate: false, if_not_exists: true
    validate_foreign_key :wires, :ledgers
  end

  def down
    remove_reference :wires, :ledger, foreign_key: true, index: true
  end

end
