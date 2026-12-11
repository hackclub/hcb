# frozen_string_literal: true

class RequireLedgerOnIncreaseChecks < ActiveRecord::Migration[8.1]
  disable_ddl_transaction!

  # Validating a check constraint first lets SET NOT NULL skip its own full
  # table scan, so the table isn't locked while it's checked.
  def up
    add_check_constraint :increase_checks, "ledger_id IS NOT NULL", name: "increase_checks_ledger_id_null", validate: false
    validate_check_constraint :increase_checks, name: "increase_checks_ledger_id_null"
    change_column_null :increase_checks, :ledger_id, false
    remove_check_constraint :increase_checks, name: "increase_checks_ledger_id_null"
  end

  def down
    change_column_null :increase_checks, :ledger_id, true
  end

end
