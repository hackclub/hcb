# frozen_string_literal: true

# HcbCode finds its reimbursement expense payout and payout holding by the
# `hcb_code` string. Neither table indexes it, so each lookup scans the table.
# A row's code is built from its own id, so the indexes can be unique.
class AddUniqueHcbCodeIndexesToReimbursementPayouts < ActiveRecord::Migration[8.1]
  disable_ddl_transaction!

  def up
    # A concurrent build waits for older transactions to finish. The build's
    # lock doesn't block reads or writes, so it can wait longer than the
    # default lock timeout instead of failing the deploy.
    safety_assured { execute "SET lock_timeout = '2min'" }

    # A failed concurrent build leaves an invalid index behind, which
    # `if_not_exists` would otherwise skip. Drop it so it's rebuilt.
    if index_exists?(:reimbursement_expense_payouts, :hcb_code, valid: false)
      remove_index :reimbursement_expense_payouts, :hcb_code, algorithm: :concurrently
    end

    # HcbCode#reimbursement_expense_payout: memos, HcbCode#linked_object and the transaction list's preload
    add_index :reimbursement_expense_payouts, :hcb_code, unique: true, algorithm: :concurrently, if_not_exists: true

    # A failed concurrent build leaves an invalid index behind, which
    # `if_not_exists` would otherwise skip. Drop it so it's rebuilt.
    if index_exists?(:reimbursement_payout_holdings, :hcb_code, valid: false)
      remove_index :reimbursement_payout_holdings, :hcb_code, algorithm: :concurrently
    end

    # HcbCode#reimbursement_payout_holding: memos, HcbCode#linked_object and the transaction page
    add_index :reimbursement_payout_holdings, :hcb_code, unique: true, algorithm: :concurrently, if_not_exists: true
  end

  def down
    remove_index :reimbursement_expense_payouts, :hcb_code, algorithm: :concurrently, if_exists: true
    remove_index :reimbursement_payout_holdings, :hcb_code, algorithm: :concurrently, if_exists: true
  end

end
