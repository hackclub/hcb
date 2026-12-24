# frozen_string_literal: true

# Saving or deleting a Google Workspace looks it up by domain, and changing a
# user's email checks the new address against every organization's accounts and
# aliases. Without these indexes, each of those lookups scans its whole table.
class AddGSuiteLookupIndexes < ActiveRecord::Migration[8.1]
  disable_ddl_transaction!

  INDEXES = {
    # GSuite's uniqueness validation and Partners::Google::GSuite::DeleteDomain
    g_suites: :domain,
    # User::EmailUpdate, which rejects addresses on an organization's Google Workspace
    g_suite_accounts: :address,
    # The same check in User::EmailUpdate
    g_suite_aliases: :address,
  }.freeze

  def up
    # A concurrent build waits for older transactions to finish. The build's
    # lock doesn't block reads or writes, so it can wait longer than the
    # default lock timeout instead of failing the deploy.
    safety_assured { execute "SET lock_timeout = '2min'" }

    INDEXES.each do |table, column|
      # A failed concurrent build leaves an invalid index behind, which
      # `if_not_exists` would otherwise skip. Drop it so it's rebuilt.
      if index_exists?(table, column, valid: false)
        remove_index table, column, algorithm: :concurrently
      end

      add_index table, column, algorithm: :concurrently, if_not_exists: true
    end
  end

  def down
    INDEXES.each do |table, column|
      remove_index table, column, algorithm: :concurrently, if_exists: true
    end
  end

end
