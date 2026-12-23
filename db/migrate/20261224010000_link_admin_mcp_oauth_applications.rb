# frozen_string_literal: true

class LinkAdminMcpOauthApplications < ActiveRecord::Migration[8.1]
  def change
    change_column_null :admin_mcp_connections, :token_digest, true
    add_reference :admin_mcp_connections, :oauth_application, index: false
  end
end
