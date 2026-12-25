# frozen_string_literal: true

class RemoveRetiredAdminMcpFeeWaiverPermissions < ActiveRecord::Migration[8.1]
  def up
    safety_assured do
      execute <<~SQL
        UPDATE admin_mcp_connections
        SET action_permissions = action_permissions - 'toggle_fee_waiver_eligibility'
        WHERE jsonb_exists(action_permissions, 'toggle_fee_waiver_eligibility')
      SQL
    end
  end

  def down
    raise ActiveRecord::IrreversibleMigration, "Retired fee waiver permissions cannot be restored"
  end

end
