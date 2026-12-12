class AddDisbursementTransferTypeNotNullCheckConstraint < ActiveRecord::Migration[8.1]
  def change
    add_check_constraint :disbursements, "transfer_type IS NOT NULL", name: "disbursements_transfer_type_null", validate: false
  end
end
