# frozen_string_literal: true

class CreateAdminMcpAuditLogs < ActiveRecord::Migration[8.1]
  def change
    create_table :admin_mcp_audit_logs do |t|
      t.references :user, null: false, foreign_key: true
      t.references :api_token, foreign_key: true
      t.string :tool_name, null: false
      t.text :statement
      t.jsonb :arguments, null: false, default: {}
      t.integer :row_count
      t.integer :byte_size
      t.integer :duration_ms
      t.string :status, null: false
      t.text :error_message
      t.datetime :created_at, null: false
    end

    add_index :admin_mcp_audit_logs, :created_at
    add_index :admin_mcp_audit_logs, [:user_id, :created_at]
    add_index :admin_mcp_audit_logs, [:tool_name, :created_at]
  end

end
