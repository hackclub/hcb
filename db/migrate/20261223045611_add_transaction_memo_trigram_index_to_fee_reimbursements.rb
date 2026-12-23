# frozen_string_literal: true

# CanonicalTransaction#linked_object finds the fee reimbursement behind a bank
# memo with `transaction_memo ILIKE '%…%'`. A btree index can't serve a match in
# the middle of a string, so the lookup reads row after row until one matches.
class AddTransactionMemoTrigramIndexToFeeReimbursements < ActiveRecord::Migration[8.1]
  disable_ddl_transaction!

  def up
    # A concurrent build waits for older transactions to finish. The build's
    # lock doesn't block reads or writes, so it can wait longer than the
    # default lock timeout instead of failing the deploy.
    safety_assured { execute "SET lock_timeout = '2min'" }

    # Provides the gin_trgm_ops operator class
    enable_extension "pg_trgm"

    # A failed concurrent build leaves an invalid index behind, which
    # `if_not_exists` would otherwise skip. Drop it so it's rebuilt.
    if index_exists?(:fee_reimbursements, name: "index_fee_reimbursements_on_transaction_memo_trigram", valid: false)
      remove_index :fee_reimbursements, name: "index_fee_reimbursements_on_transaction_memo_trigram", algorithm: :concurrently
    end

    # LinkedObject#likely_invoice_or_donation_for_fee_refund, for "FEE REFUND … FROM ACCOUNT …" bank memos
    add_index :fee_reimbursements, :transaction_memo,
              using: :gin, opclass: :gin_trgm_ops,
              name: "index_fee_reimbursements_on_transaction_memo_trigram",
              algorithm: :concurrently, if_not_exists: true
  end

  def down
    remove_index :fee_reimbursements, name: "index_fee_reimbursements_on_transaction_memo_trigram", algorithm: :concurrently, if_exists: true
    disable_extension "pg_trgm"
  end

end
