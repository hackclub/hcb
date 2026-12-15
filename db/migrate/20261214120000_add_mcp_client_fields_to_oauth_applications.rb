# frozen_string_literal: true

class AddMcpClientFieldsToOauthApplications < ActiveRecord::Migration[8.1]
  def change
    # MCP clients (AI assistants) register themselves through a Client ID
    # Metadata Document or Dynamic Client Registration. Their tokens are only
    # accepted by the HCB MCP server (/mcp), never by the v4 API.
    change_table :oauth_applications, bulk: true do |t|
      t.boolean :mcp_client, default: false, null: false
      t.string :registration_type
      t.string :client_uri
      t.datetime :metadata_fetched_at
    end
  end

end
