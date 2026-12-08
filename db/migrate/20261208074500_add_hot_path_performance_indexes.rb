# frozen_string_literal: true

# Adds concurrent btree indexes on high-traffic lookup/filter columns that
# currently trigger full sequential scans on hot requests, webhooks, and
# recurring jobs.
class AddHotPathPerformanceIndexes < ActiveRecord::Migration[8.1]
  disable_ddl_transaction!

  INDEXES = [
    [:events, :slug, {}],
    [:donations, :stripe_payment_intent_id, {}],
    [:donations, :url_hash, {}],
    [
      :user_sessions,
      :last_seen_at,
      {
        where: "last_seen_at IS NOT NULL AND impersonated_by_id IS NULL",
        name: "index_user_sessions_on_last_seen_at_non_impersonated"
      }
    ],
    [:activities, :created_at, {}],
    [:canonical_transactions, :created_at, {}],
    [:versions, [:item_type, :created_at], {}],
    [:hcb_codes_tags, [:tag_id, :hcb_code_id], {}],
    [:employees, [:entity_type, :entity_id], {}],
    [:raw_stripe_transactions, :stripe_transaction_id, {}],
    [
      :raw_column_transactions,
      [:column_report_id, :transaction_index],
      { name: "index_raw_column_txs_on_report_and_index" }
    ],
    [:raw_plaid_transactions, :plaid_transaction_id, {}]
  ].freeze

  def up
    # A concurrent build waits for older transactions to finish without blocking
    # reads or writes, so give it a wider lock timeout than the default.
    safety_assured { execute "SET lock_timeout = '2min'" }

    INDEXES.each do |table, columns, options|
      name = options[:name] || index_name(table, columns)

      if index_exists?(table, columns, name:, valid: false)
        remove_index table, name:, algorithm: :concurrently
      end

      add_index table, columns, **options, algorithm: :concurrently, if_not_exists: true
    end
  end

  def down
    INDEXES.each do |table, columns, options|
      name = options[:name] || index_name(table, columns)
      remove_index table, name:, algorithm: :concurrently, if_exists: true
    end
  end

end
