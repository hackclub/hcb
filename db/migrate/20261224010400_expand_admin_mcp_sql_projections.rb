# frozen_string_literal: true

class ExpandAdminMcpSqlProjections < ActiveRecord::Migration[8.1]
  def up
    AdminMcp::SqlBoundary.install!(connection)
  end

  def down
    %w[recurring_donations g_suites announcements documents organizer_positions organizer_position_invites].each do |table|
      execute "DROP VIEW IF EXISTS #{connection.quote_table_name("admin_mcp_sql.#{table}")}"
    end
  end

end
