# frozen_string_literal: true

class IndexAdminMcpOauthConnections < ActiveRecord::Migration[8.1]
  disable_ddl_transaction!

  def change
    add_index :admin_mcp_connections, [:user_id, :oauth_application_id], unique: true,
              where: "oauth_application_id IS NOT NULL", algorithm: :concurrently
  end
end
