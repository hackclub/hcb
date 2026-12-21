# frozen_string_literal: true

class AddLedgerToIncreaseChecks < ActiveRecord::Migration[8.1]
  disable_ddl_transaction!

  def up
    add_reference :increase_checks, :ledger, index: { algorithm: :concurrently, if_not_exists: true }, if_not_exists: true
    add_foreign_key :increase_checks, :ledgers, validate: false, if_not_exists: true
    validate_foreign_key :increase_checks, :ledgers
  end

  def down
    remove_reference :increase_checks, :ledger, foreign_key: true, index: true
  end

end
