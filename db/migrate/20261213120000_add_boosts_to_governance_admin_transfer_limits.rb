# frozen_string_literal: true

class AddBoostsToGovernanceAdminTransferLimits < ActiveRecord::Migration[8.1]
  def change
    change_table :governance_admin_transfer_limits, bulk: true do |t|
      t.text :boosts
      t.text :boost_reason
    end

    add_column :governance_admin_transfer_approval_attempts, :current_limit_boosts, :text
  end

end
