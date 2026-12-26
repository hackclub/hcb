# frozen_string_literal: true

class CreateAdminMcpTables < ActiveRecord::Migration[8.1]
  def change
    # One agent, connected by one person. Its settings (R6, R8) live here.
    create_table :admin_mcp_connections do |t|
      t.references :user, null: false, foreign_key: true
      t.references :application, null: false, foreign_key: { to_table: :oauth_applications }
      t.string :name, null: false
      t.boolean :pretend_is_not_admin, null: false, default: false
      t.jsonb :action_rules, null: false, default: {}
      t.jsonb :record_limits, null: false, default: {}
      t.datetime :last_used_at
      t.datetime :disconnected_at
      t.timestamps
    end
    add_index :admin_mcp_connections, [:user_id, :application_id], unique: true, where: "disconnected_at IS NULL", name: "index_admin_mcp_connections_active"

    # One call to `submit`: SQL an agent wrote, and what a person decided.
    create_table :admin_mcp_submissions do |t|
      t.references :connection, null: false, foreign_key: { to_table: :admin_mcp_connections }
      t.text :sql, null: false
      t.text :reason, null: false
      t.string :idempotency_key, null: false
      t.string :fingerprint, null: false
      t.string :status, null: false
      t.references :decided_by, foreign_key: { to_table: :users }
      t.datetime :decided_at
      t.text :decision_note
      t.timestamps
    end
    add_index :admin_mcp_submissions, [:connection_id, :idempotency_key], unique: true, name: "index_admin_mcp_submissions_idempotency"
    add_index :admin_mcp_submissions, [:connection_id, :fingerprint]
    add_index :admin_mcp_submissions, :status

    # Each action a submission asks for, in order.
    create_table :admin_mcp_actions do |t|
      t.references :submission, null: false, foreign_key: { to_table: :admin_mcp_submissions }
      t.integer :position, null: false
      t.string :kind, null: false
      t.jsonb :params, null: false, default: {}
      t.string :label
      t.jsonb :depends_on, null: false, default: []
      t.integer :atomic_group
      t.boolean :needs_approval, null: false
      t.string :status, null: false
      t.jsonb :state_at_request, null: false, default: {}
      t.jsonb :shown, null: false, default: {}
      t.jsonb :changes_made, null: false, default: {}
      t.jsonb :result, null: false, default: {}
      t.text :error
      t.string :record_type
      t.bigint :record_id
      t.references :approved_by, foreign_key: { to_table: :users }
      t.datetime :ran_at
      t.references :undone_by, foreign_key: { to_table: :users }
      t.datetime :undone_at
      t.timestamps
    end
    add_index :admin_mcp_actions, [:submission_id, :position], unique: true
    add_index :admin_mcp_actions, [:record_type, :record_id]

    # Sensitive cells a person agreed to share with one agent.
    create_table :admin_mcp_disclosures do |t|
      t.references :connection, null: false, foreign_key: { to_table: :admin_mcp_connections }
      t.references :action, null: false, foreign_key: { to_table: :admin_mcp_actions }
      t.string :table_name, null: false
      t.string :column_name, null: false
      t.bigint :record_id, null: false
      t.datetime :expires_at, null: false
      t.integer :read_count, null: false, default: 0
      t.datetime :last_read_at
      t.timestamps
    end
    add_index :admin_mcp_disclosures, [:connection_id, :table_name, :record_id], name: "index_admin_mcp_disclosures_cell"

    # Every tool call (L1).
    create_table :admin_mcp_calls do |t|
      t.references :connection, null: false, foreign_key: { to_table: :admin_mcp_connections }
      t.string :tool, null: false
      t.text :sql
      t.text :goal
      t.jsonb :tables, null: false, default: []
      t.integer :row_count
      t.boolean :truncated, null: false, default: false
      t.integer :duration_ms
      t.text :error
      t.string :mode, null: false
      t.datetime :created_at, null: false
    end
    add_index :admin_mcp_calls, :created_at

    # What agents needed and couldn't get (L3), and fixes they suggest (L4).
    create_table :admin_mcp_feedback do |t|
      t.references :connection, null: false, foreign_key: { to_table: :admin_mcp_connections }
      t.text :needed, null: false
      t.text :tried
      t.text :suggestion
      t.timestamps
    end
  end

end
