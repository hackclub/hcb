class AddAchTransferEventIdNotNullCheckConstraint < ActiveRecord::Migration[8.1]
  def change
    add_check_constraint :ach_transfers, "event_id IS NOT NULL", name: "ach_transfers_event_id_null", validate: false
  end
end
