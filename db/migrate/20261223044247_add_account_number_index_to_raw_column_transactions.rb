# frozen_string_literal: true

# The organization account number page selects raw Column transactions by
# `column_transaction->>'account_number_id'`. Nothing indexes that expression,
# so Postgres tests it row by row, over the organization's ledger or this table.
class AddAccountNumberIndexToRawColumnTransactions < ActiveRecord::Migration[8.1]
  disable_ddl_transaction!

  def up
    # A concurrent build waits for older transactions to finish. The build's
    # lock doesn't block reads or writes, so it can wait longer than the
    # default lock timeout instead of failing the deploy.
    safety_assured { execute "SET lock_timeout = '2min'" }

    # A failed concurrent build leaves an invalid index behind, which
    # `if_not_exists` would otherwise skip. Drop it so it's rebuilt.
    if index_exists?(:raw_column_transactions, name: "index_raw_column_transactions_on_account_number_id", valid: false)
      remove_index :raw_column_transactions, name: "index_raw_column_transactions_on_account_number_id", algorithm: :concurrently
    end

    # The organization account number page (EventsController#account_number)
    add_index :raw_column_transactions,
              "(column_transaction ->> 'account_number_id')",
              name: "index_raw_column_transactions_on_account_number_id",
              algorithm: :concurrently, if_not_exists: true

    # Until the table is analyzed, Postgres has no statistics for the new
    # expression and overestimates its matches, so it rarely picks the index.
    # This doesn't block reads or writes.
    safety_assured { execute "ANALYZE raw_column_transactions" }
  end

  def down
    remove_index :raw_column_transactions, name: "index_raw_column_transactions_on_account_number_id", algorithm: :concurrently, if_exists: true
  end

end
