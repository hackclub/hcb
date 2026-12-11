class ValidateDisbursementTransferTypeNotNullCheckConstraint < ActiveRecord::Migration[8.1]
  def up
    validate_check_constraint :disbursements, name: "disbursements_transfer_type_null"
    change_column_null :disbursements, :transfer_type, false
    remove_check_constraint :disbursements, name: "disbursements_transfer_type_null"
  end

  def down
    add_check_constraint :disbursements, "transfer_type IS NOT NULL", name: "disbursements_transfer_type_null", validate: false
    change_column_null :disbursements, :transfer_type, true
  end
end
