# frozen_string_literal: true

# Pending transaction imports (Stripe webhooks, the nightly job) and Donation,
# Invoice, BankFee and AchTransfer look up a raw pending row by the id of the
# record it was made from. With only a primary key, each lookup scans the table.
class AddUniqueIndexesToRawPendingTransactions < ActiveRecord::Migration[8.1]
  disable_ddl_transaction!

  # Each table's column holding the id of the record its rows are made from.
  COLUMNS = {
    raw_pending_donation_transactions: :donation_transaction_id,
    raw_pending_invoice_transactions: :invoice_transaction_id,
    raw_pending_bank_fee_transactions: :bank_fee_transaction_id,
    raw_pending_outgoing_ach_transactions: :ach_transaction_id,
    raw_pending_outgoing_check_transactions: :check_transaction_id
  }.freeze

  def up
    # A concurrent build waits for older transactions to finish. The build's
    # lock doesn't block reads or writes, so it can wait longer than the
    # default lock timeout instead of failing the deploy.
    safety_assured { execute "SET lock_timeout = '2min'" }

    COLUMNS.each do |table, column|
      # A failed concurrent build leaves an invalid index behind, which
      # `if_not_exists` would otherwise skip. Drop it so it's rebuilt.
      if index_exists?(table, column, valid: false)
        remove_index table, column, algorithm: :concurrently
      end

      # The importers' find_or_initialize_by. Unique, as a source record has at most one raw pending row.
      add_index table, column, unique: true, algorithm: :concurrently, if_not_exists: true
    end
  end

  def down
    COLUMNS.each do |table, column|
      remove_index table, column, algorithm: :concurrently, if_exists: true
    end
  end

end
