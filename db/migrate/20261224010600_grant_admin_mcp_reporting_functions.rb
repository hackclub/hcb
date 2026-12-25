# frozen_string_literal: true

class GrantAdminMcpReportingFunctions < ActiveRecord::Migration[8.1]
  def change
    reversible do |direction|
      functions = 'pg_catalog.pg_typeof("any"), pg_catalog.pg_column_size("any")'
      direction.up { safety_assured { execute "GRANT EXECUTE ON FUNCTION #{functions} TO admin_mcp_readonly" } }
      direction.down { safety_assured { execute "REVOKE EXECUTE ON FUNCTION #{functions} FROM admin_mcp_readonly" } }
    end
  end
end
