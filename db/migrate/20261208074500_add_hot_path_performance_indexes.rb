# frozen_string_literal: true

# Adds concurrent btree indexes on columns that hot requests, webhooks, and
# recurring jobs look rows up by, which currently need a sequential scan.
class AddHotPathPerformanceIndexes < ActiveRecord::Migration[8.1]
  disable_ddl_transaction!

  def up
    # A concurrent build waits for older transactions to finish. The build's
    # lock doesn't block reads or writes, so it can wait longer than the
    # default lock timeout instead of failing the deploy.
    safety_assured { execute "SET lock_timeout = '2min'" }

    # Event.friendly.find, on every organization page
    add_index :events, :slug, algorithm: :concurrently, if_not_exists: true

    # Stripe webhooks and the donation finish page
    add_index :donations, :stripe_payment_intent_id, algorithm: :concurrently, if_not_exists: true

    # Public donation pages
    add_index :donations, :url_hash, algorithm: :concurrently, if_not_exists: true

    # User.active and the "N online" count, both scoped to non-impersonated sessions
    add_index :user_sessions, :last_seen_at,
              name: "index_user_sessions_on_last_seen_at_non_impersonated",
              where: "last_seen_at IS NOT NULL AND impersonated_by_id IS NULL",
              algorithm: :concurrently, if_not_exists: true

    # The admin activity feed, ordered by created_at
    add_index :activities, :created_at, algorithm: :concurrently, if_not_exists: true

    # Reimbursement::Expense::ApprovedNotificationJob (versions of one type from the last 20 minutes)
    add_index :versions, [:item_type, :created_at], algorithm: :concurrently, if_not_exists: true

    # User#jobs, checked when rendering the nav
    add_index :employees, [:entity_type, :entity_id], algorithm: :concurrently, if_not_exists: true

    # Transaction imports, which look up each row before inserting it
    add_index :raw_stripe_transactions, :stripe_transaction_id, algorithm: :concurrently, if_not_exists: true
    add_index :raw_column_transactions, [:column_report_id, :transaction_index],
              name: "index_raw_column_txs_on_report_and_index",
              algorithm: :concurrently, if_not_exists: true
    add_index :raw_plaid_transactions, :plaid_transaction_id, algorithm: :concurrently, if_not_exists: true
  end

  def down
    remove_index :events, :slug, algorithm: :concurrently, if_exists: true
    remove_index :donations, :stripe_payment_intent_id, algorithm: :concurrently, if_exists: true
    remove_index :donations, :url_hash, algorithm: :concurrently, if_exists: true
    remove_index :user_sessions, name: "index_user_sessions_on_last_seen_at_non_impersonated", algorithm: :concurrently, if_exists: true
    remove_index :activities, :created_at, algorithm: :concurrently, if_exists: true
    remove_index :versions, [:item_type, :created_at], algorithm: :concurrently, if_exists: true
    remove_index :employees, [:entity_type, :entity_id], algorithm: :concurrently, if_exists: true
    remove_index :raw_stripe_transactions, :stripe_transaction_id, algorithm: :concurrently, if_exists: true
    remove_index :raw_column_transactions, name: "index_raw_column_txs_on_report_and_index", algorithm: :concurrently, if_exists: true
    remove_index :raw_plaid_transactions, :plaid_transaction_id, algorithm: :concurrently, if_exists: true
  end

end
