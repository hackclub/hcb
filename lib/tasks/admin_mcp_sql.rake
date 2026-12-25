# frozen_string_literal: true

namespace :admin_mcp do
  desc "Install Admin MCP reporting views and database ACLs after a local schema load"
  task install_sql_boundary: :environment do
    abort "Use the database migration outside development and test" unless Rails.env.local?

    ActiveRecord::Base.connection_pool.with_connection do |connection|
      AdminMcp::SqlBoundary.install!(connection)
    end
  end
end
