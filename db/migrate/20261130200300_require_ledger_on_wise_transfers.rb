# frozen_string_literal: true

class RequireLedgerOnWiseTransfers < ActiveRecord::Migration[8.1]
  disable_ddl_transaction!

  # Validating a check constraint first lets SET NOT NULL skip its own full
  # table scan, so the table isn't locked while it's checked.
  def up
    add_check_constraint :wise_transfers, "ledger_id IS NOT NULL", name: "wise_transfers_ledger_id_null", validate: false
    validate_check_constraint :wise_transfers, name: "wise_transfers_ledger_id_null"
    change_column_null :wise_transfers, :ledger_id, false
    remove_check_constraint :wise_transfers, name: "wise_transfers_ledger_id_null"
  end

  def down
    change_column_null :wise_transfers, :ledger_id, true
  end

end
