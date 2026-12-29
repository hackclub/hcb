# frozen_string_literal: true

class CreateAdminMcpTables < ActiveRecord::Migration[8.1]
  def change
    create_table :admin_mcp_connections do |t|
      t.references :user, null: false, foreign_key: true
      t.references :api_token, null: true, foreign_key: true, index: { unique: true }
      t.string :name, null: false, default: "MCP Agent"
      t.boolean :pretend_is_not_admin, null: false, default: false
      t.jsonb :action_policies, null: false, default: {}
      t.jsonb :record_scopes, null: false, default: {}
      t.datetime :disconnected_at

      t.timestamps
    end

    create_table :admin_mcp_requests do |t|
      t.string :request_uid, null: false
      t.references :connection, null: false, foreign_key: { to_table: :admin_mcp_connections }
      t.references :requester, null: false, foreign_key: { to_table: :users }
      t.references :approver, null: true, foreign_key: { to_table: :users }
      t.string :idempotency_key
      t.string :status, null: false, default: "pending"
      t.boolean :requires_approval, null: false, default: true
      t.boolean :auto_executed, null: false, default: false
      t.text :agent_reason
      t.string :risk_level, null: false, default: "low"
      t.jsonb :risk_reasons, null: false, default: []
      t.jsonb :steps, null: false, default: []
      t.text :decision_note
      t.datetime :approved_at
      t.datetime :rejected_at
      t.datetime :executed_at
      t.datetime :canceled_at
      t.datetime :expires_at

      t.timestamps
    end

    add_index :admin_mcp_requests, :request_uid, unique: true
    add_index :admin_mcp_requests, [:connection_id, :idempotency_key],
              unique: true,
              where: "idempotency_key IS NOT NULL",
              name: "index_admin_mcp_requests_on_connection_and_idempotency"
    add_index :admin_mcp_requests, [:status, :created_at]

    create_table :admin_mcp_sensitive_grants do |t|
      t.references :request, null: false, foreign_key: { to_table: :admin_mcp_requests }
      t.references :connection, null: false, foreign_key: { to_table: :admin_mcp_connections }
      t.references :approver, null: false, foreign_key: { to_table: :users }
      t.string :record_type, null: false
      t.bigint :record_id, null: false
      t.jsonb :fields, null: false, default: []
      t.datetime :expires_at, null: false

      t.timestamps
    end

    add_index :admin_mcp_sensitive_grants, [:connection_id, :record_type, :record_id],
              name: "index_admin_mcp_sensitive_grants_lookup"

    create_table :admin_mcp_tool_logs do |t|
      t.references :connection, null: true, foreign_key: { to_table: :admin_mcp_connections }
      t.references :user, null: false, foreign_key: true
      t.string :session_trace_id
      t.string :tool_name, null: false
      t.text :intent
      t.jsonb :operations, null: false, default: []
      t.jsonb :arguments_summary, null: false, default: {}
      t.string :status, null: false, default: "ok"
      t.string :error_code
      t.text :error_message
      t.integer :duration_ms
      t.integer :record_count
      t.boolean :is_retry, null: false, default: false
      t.jsonb :gap_report

      t.timestamps
    end

    add_index :admin_mcp_tool_logs, [:user_id, :created_at]
    add_index :admin_mcp_tool_logs, :session_trace_id
    add_index :admin_mcp_tool_logs, :status
  end

end
