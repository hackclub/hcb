# frozen_string_literal: true

class InstallAdminMcpSqlBoundary < ActiveRecord::Migration[8.1]
  def up
    AdminMcp::SqlBoundary.install!(connection)
  end

  def down
    raise ActiveRecord::IrreversibleMigration, "Restoring database ACLs requires the pre-migration grants"
  end

end
