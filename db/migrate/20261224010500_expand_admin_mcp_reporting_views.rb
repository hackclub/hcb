# frozen_string_literal: true

class ExpandAdminMcpReportingViews < ActiveRecord::Migration[8.1]
  def up
    AdminMcp::SqlBoundary.install!(connection)
  end

  def down
    %w[reimbursement_expenses fees raw_stripe_transactions canonical_pending_transactions ledgers ledger_mappings].each do |table|
      execute "DROP VIEW IF EXISTS #{connection.quote_table_name("admin_mcp_sql.#{table}")}"
    end
  end

end
