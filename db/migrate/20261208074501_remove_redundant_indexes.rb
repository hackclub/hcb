# frozen_string_literal: true

# Drops indexes that an existing index on the same table already covers,
# which cuts write amplification, WAL volume, and buffer-cache footprint.
class RemoveRedundantIndexes < ActiveRecord::Migration[8.1]
  disable_ddl_transaction!

  def up
    safety_assured { execute "SET lock_timeout = '2min'" }

    # Reversed copies of the polymorphic (type, id) indexes. Lookups always
    # filter on both columns, so the (type, id) indexes serve them.
    remove_index :activities, name: "index_activities_on_owner_id_and_owner_type", algorithm: :concurrently, if_exists: true
    remove_index :activities, name: "index_activities_on_recipient_id_and_recipient_type", algorithm: :concurrently, if_exists: true
    remove_index :activities, name: "index_activities_on_trackable_id_and_trackable_type", algorithm: :concurrently, if_exists: true
    remove_index :comments, name: "index_comments_on_commentable_id_and_commentable_type", algorithm: :concurrently, if_exists: true

    # Duplicate of the unique index on the same column
    remove_index :canonical_pending_transactions, name: "index_canonical_pending_txs_on_rpct_id", algorithm: :concurrently, if_exists: true

    # Leading column of an existing composite index
    remove_index :ledger_mappings, name: "index_ledger_mappings_on_ledger_id", algorithm: :concurrently, if_exists: true
    remove_index :canonical_event_mappings, name: "index_canonical_event_mappings_on_event_id", algorithm: :concurrently, if_exists: true
    remove_index :canonical_pending_event_mappings, name: "index_canonical_pending_event_mappings_on_event_id", algorithm: :concurrently, if_exists: true
    remove_index :logins, name: "index_logins_on_user_id", algorithm: :concurrently, if_exists: true
  end

  def down
    safety_assured { execute "SET lock_timeout = '2min'" }

    add_index :activities, [:owner_id, :owner_type], name: "index_activities_on_owner_id_and_owner_type", algorithm: :concurrently, if_not_exists: true
    add_index :activities, [:recipient_id, :recipient_type], name: "index_activities_on_recipient_id_and_recipient_type", algorithm: :concurrently, if_not_exists: true
    add_index :activities, [:trackable_id, :trackable_type], name: "index_activities_on_trackable_id_and_trackable_type", algorithm: :concurrently, if_not_exists: true
    add_index :comments, [:commentable_id, :commentable_type], name: "index_comments_on_commentable_id_and_commentable_type", algorithm: :concurrently, if_not_exists: true
    add_index :canonical_pending_transactions, :raw_pending_column_transaction_id, name: "index_canonical_pending_txs_on_rpct_id", algorithm: :concurrently, if_not_exists: true
    add_index :ledger_mappings, :ledger_id, name: "index_ledger_mappings_on_ledger_id", algorithm: :concurrently, if_not_exists: true
    add_index :canonical_event_mappings, :event_id, name: "index_canonical_event_mappings_on_event_id", algorithm: :concurrently, if_not_exists: true
    add_index :canonical_pending_event_mappings, :event_id, name: "index_canonical_pending_event_mappings_on_event_id", algorithm: :concurrently, if_not_exists: true
    add_index :logins, :user_id, name: "index_logins_on_user_id", algorithm: :concurrently, if_not_exists: true
  end

end
