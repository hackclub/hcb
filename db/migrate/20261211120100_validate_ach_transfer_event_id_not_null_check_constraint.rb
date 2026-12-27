class ValidateAchTransferEventIdNotNullCheckConstraint < ActiveRecord::Migration[8.1]
  def up
    validate_check_constraint :ach_transfers, name: "ach_transfers_event_id_null"
    change_column_null :ach_transfers, :event_id, false
    remove_check_constraint :ach_transfers, name: "ach_transfers_event_id_null"
  end

  def down
    add_check_constraint :ach_transfers, "event_id IS NOT NULL", name: "ach_transfers_event_id_null", validate: false
    change_column_null :ach_transfers, :event_id, true
  end
end
