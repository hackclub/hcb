# frozen_string_literal: true

# Each user gets a non-primary ledger holding the card charges they still owe a
# receipt for (User#missing_receipts_ledger). A non-primary ledger can't carry
# an owner (see the ledgers_owner_rules check constraint), so the link lives
# on the user.
class AddMissingReceiptsLedgerToUsers < ActiveRecord::Migration[8.1]
  disable_ddl_transaction!

  def up
    add_reference :users, :missing_receipts_ledger, index: { algorithm: :concurrently, unique: true, if_not_exists: true }, if_not_exists: true
    add_foreign_key :users, :ledgers, column: :missing_receipts_ledger_id, validate: false, if_not_exists: true
    validate_foreign_key :users, :ledgers, column: :missing_receipts_ledger_id
  end

  def down
    remove_reference :users, :missing_receipts_ledger, foreign_key: { to_table: :ledgers }, index: true
  end

end
