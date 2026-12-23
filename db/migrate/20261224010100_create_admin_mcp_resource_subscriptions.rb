# frozen_string_literal: true

class CreateAdminMcpResourceSubscriptions < ActiveRecord::Migration[8.1]
  def change
    create_table :admin_mcp_resource_subscriptions do |t|
      t.references :connection, null: false, index: false, foreign_key: { to_table: :admin_mcp_connections }
      t.string :session_key, null: false
      t.string :uri, null: false
      t.string :fingerprint, null: false
      t.datetime :expires_at, null: false

      t.index [:connection_id, :session_key, :uri], unique: true
    end
  end
end
