# frozen_string_literal: true

# ACH transfers, checks, and PayPal transfers look up their employee payment by
# payout when they're updated (see Payoutable). Without an index, each lookup
# scans the whole table, even when the transfer has no employee payment.
class AddPayoutIndexToEmployeePayments < ActiveRecord::Migration[8.1]
  disable_ddl_transaction!

  def up
    # A concurrent build waits for older transactions to finish. The build's
    # lock doesn't block reads or writes, so it can wait longer than the
    # default lock timeout instead of failing the deploy.
    safety_assured { execute "SET lock_timeout = '2min'" }

    # A failed concurrent build leaves an invalid index behind, which
    # `if_not_exists` would otherwise skip. Drop it so it's rebuilt.
    if index_exists?(:employee_payments, [:payout_type, :payout_id], valid: false)
      remove_index :employee_payments, [:payout_type, :payout_id], algorithm: :concurrently
    end

    # The employee_payment association on AchTransfer, IncreaseCheck, and PaypalTransfer
    add_index :employee_payments, [:payout_type, :payout_id], algorithm: :concurrently, if_not_exists: true
  end

  def down
    remove_index :employee_payments, [:payout_type, :payout_id], algorithm: :concurrently, if_exists: true
  end

end
