# frozen_string_literal: true

# Drops indexes that are strictly redundant with an existing composite or
# unique index on the same table, reducing write amplification, WAL volume,
# autovacuum overhead, and buffer-cache footprint.
class RemoveRedundantIndexes < ActiveRecord::Migration[8.1]
  disable_ddl_transaction!

  REDUNDANT_INDEXES = [
    [:activities, [:owner_id, :owner_type], "index_activities_on_owner_id_and_owner_type"],
    [:activities, [:recipient_id, :recipient_type], "index_activities_on_recipient_id_and_recipient_type"],
    [:activities, [:trackable_id, :trackable_type], "index_activities_on_trackable_id_and_trackable_type"],
    [:comments, [:commentable_id, :commentable_type], "index_comments_on_commentable_id_and_commentable_type"],
    [:canonical_pending_transactions, :raw_pending_column_transaction_id, "index_canonical_pending_txs_on_rpct_id"],
    [:ledger_mappings, :ledger_id, "index_ledger_mappings_on_ledger_id"],
    [:canonical_event_mappings, :event_id, "index_canonical_event_mappings_on_event_id"],
    [:canonical_pending_event_mappings, :event_id, "index_canonical_pending_event_mappings_on_event_id"],
    [:logins, :user_id, "index_logins_on_user_id"]
  ].freeze

  def up
    safety_assured { execute "SET lock_timeout = '2min'" }

    REDUNDANT_INDEXES.each do |table, _columns, name|
      remove_index table, name:, algorithm: :concurrently, if_exists: true
    end
  end

  def down
    safety_assured { execute "SET lock_timeout = '2min'" }

    REDUNDANT_INDEXES.each do |table, columns, name|
      add_index table, columns, name:, algorithm: :concurrently, if_not_exists: true
    end
  end

end
