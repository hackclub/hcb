# frozen_string_literal: true

require "rails_helper"
require Rails.root.join("db/migrate/20261224010800_remove_retired_admin_mcp_fee_waiver_permissions")

RSpec.describe RemoveRetiredAdminMcpFeeWaiverPermissions do
  it "removes only the retired action override so existing connections can still be disconnected" do
    user = create(:user, access_level: :admin)
    permissions = { "claim_point_of_contact" => "block" }
    connection, = AdminMcp::Connection.generate_for(user:, name: "Existing agent", action_permissions: permissions)
    unaffected, = AdminMcp::Connection.generate_for(user:, name: "Other agent", action_permissions: permissions)
    connection.update_column(:action_permissions, permissions.merge("toggle_fee_waiver_eligibility" => "block"))

    described_class.new.migrate(:up)

    expect(connection.reload.action_permissions).to eq(permissions)
    expect(unaffected.reload.action_permissions).to eq(permissions)
    connection.disconnect!
    expect(connection).to be_revoked_at
  end
end
