# frozen_string_literal: true

class CreateAdminMcpTables < ActiveRecord::Migration[8.1]
  def change
    create_table :admin_mcp_connections do |t|
      t.references :user, null: false, foreign_key: true
      t.string :name, null: false
      t.string :token_digest, null: false
      t.boolean :pretend_is_not_admin, null: false, default: false
      t.jsonb :action_permissions, null: false, default: {}
      t.jsonb :scoped_records, null: false, default: {}
      t.datetime :revoked_at
      t.datetime :last_used_at
      t.timestamps

      t.index :token_digest, unique: true
    end

    create_table :admin_mcp_approval_batches do |t|
      t.references :connection, null: false, foreign_key: { to_table: :admin_mcp_connections }
      t.references :requested_by_user, null: false, foreign_key: { to_table: :users }
      t.references :approved_by_user, foreign_key: { to_table: :users }
      t.string :idempotency_key, null: false
      t.string :kind, null: false, default: "action"
      t.string :status, null: false, default: "pending"
      t.string :risk_level, null: false, default: "routine"
      t.jsonb :risk_reasons, null: false, default: []
      t.text :agent_reason, null: false
      t.text :rejection_reason
      t.datetime :decided_at
      t.timestamps

      t.index [:connection_id, :idempotency_key], unique: true
    end

    create_table :admin_mcp_approval_items do |t|
      t.references :batch, null: false, foreign_key: { to_table: :admin_mcp_approval_batches }
      t.integer :position, null: false, default: 0
      t.integer :depends_on_position
      t.string :action_name, null: false
      t.string :target_type
      t.bigint :target_id
      t.jsonb :parameters, null: false, default: {}
      t.string :summary, null: false
      t.string :risk_level, null: false, default: "routine"
      t.jsonb :risk_reasons, null: false, default: []
      t.string :status, null: false, default: "pending"
      t.jsonb :result, null: false, default: {}
      t.text :error_message
      t.datetime :executed_at
      t.timestamps
    end

    create_table :admin_mcp_audit_logs do |t|
      t.references :connection, null: false, foreign_key: { to_table: :admin_mcp_connections }
      t.references :user, null: false, foreign_key: true
      t.references :approved_by_user, foreign_key: { to_table: :users }
      t.references :approval_item, foreign_key: { to_table: :admin_mcp_approval_items }
      t.string :action_name, null: false
      t.string :target_type
      t.bigint :target_id
      t.boolean :needed_approval, null: false, default: false
      t.boolean :reversible, null: false, default: false
      t.datetime :undone_at
      t.references :undone_by_user, foreign_key: { to_table: :users }
      t.text :agent_reason
      t.jsonb :before_state, null: false, default: {}
      t.jsonb :after_state, null: false, default: {}
      t.jsonb :metadata, null: false, default: {}
      t.timestamps
    end

    create_table :admin_mcp_tool_call_logs do |t|
      t.references :connection, null: false, foreign_key: { to_table: :admin_mcp_connections }
      t.references :user, null: false, foreign_key: true
      t.string :sequence_id
      t.string :tool_name, null: false
      t.text :intent
      t.jsonb :arguments_redacted, null: false, default: {}
      t.string :status, null: false, default: "ok"
      t.string :error_code
      t.integer :duration_ms
      t.jsonb :metadata, null: false, default: {}
      t.timestamps
    end
  end

end
