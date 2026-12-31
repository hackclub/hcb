# frozen_string_literal: true

class RemoveFeeWaiverColumnsFromEvents < ActiveRecord::Migration[8.1]
  def change
    # The teen fee waiver perk ended on November 1st, 2025. Its job, opt-in
    # toggle and perk card were removed and Event ignores both columns.
    safety_assured do
      remove_column :events, :fee_waiver_eligible, :boolean, default: false, null: false
      remove_column :events, :fee_waiver_applied, :boolean, default: false, null: false
    end
  end

end
