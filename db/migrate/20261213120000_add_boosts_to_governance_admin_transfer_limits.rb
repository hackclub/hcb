# frozen_string_literal: true

class AddBoostsToGovernanceAdminTransferLimits < ActiveRecord::Migration[8.1]
  def change
    add_column :governance_admin_transfer_limits, :boosts, :text
    add_column :governance_admin_transfer_limits, :boost_reason, :text
    add_column :governance_admin_transfer_approval_attempts, :current_limit_boosts, :text
  end

end
