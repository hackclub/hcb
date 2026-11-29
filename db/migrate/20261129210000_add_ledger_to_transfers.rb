# frozen_string_literal: true

class AddLedgerToTransfers < ActiveRecord::Migration[8.1]
  disable_ddl_transaction!

  TABLES = %i[ach_transfers increase_checks wires wise_transfers].freeze

  def up
    TABLES.each do |table|
      add_reference table, :ledger, index: { algorithm: :concurrently, if_not_exists: true }, if_not_exists: true
      add_foreign_key table, :ledgers, validate: false, if_not_exists: true
      validate_foreign_key table, :ledgers
    end
  end

  def down
    TABLES.each do |table|
      remove_reference table, :ledger, foreign_key: true, index: true
    end
  end

end
