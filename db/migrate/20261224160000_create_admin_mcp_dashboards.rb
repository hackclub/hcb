# frozen_string_literal: true

class CreateAdminMcpDashboards < ActiveRecord::Migration[8.1]
  def change
    # A page an agent made for its person (R5). Belongs to the person, so it
    # outlives the agent.
    create_table :admin_mcp_dashboards do |t|
      t.references :user, null: false, foreign_key: true
      t.references :connection, null: false, foreign_key: { to_table: :admin_mcp_connections }
      t.string :name, null: false
      t.text :description
      t.datetime :deleted_at
      t.timestamps
    end

    # One SELECT on it. Never holds results: it runs whenever it's looked at,
    # with the settings of the agent that wrote it.
    create_table :admin_mcp_dashboard_panels do |t|
      t.references :dashboard, null: false, foreign_key: { to_table: :admin_mcp_dashboards }
      t.references :connection, null: false, foreign_key: { to_table: :admin_mcp_connections }
      t.integer :position, null: false
      t.string :title, null: false
      t.string :shows, null: false
      t.text :sql, null: false
      t.text :note
      t.datetime :deleted_at
      t.timestamps
    end
  end

end
