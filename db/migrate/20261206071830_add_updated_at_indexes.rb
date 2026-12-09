# frozen_string_literal: true

# Incremental syncs select the rows changed since their last run
# (`WHERE updated_at > ?`). Without an index, each run scans the whole table.
class AddUpdatedAtIndexes < ActiveRecord::Migration[8.1]
  disable_ddl_transaction!

  TABLES = %i[
    ach_transfers
    activities
    canonical_event_mappings
    canonical_pending_declined_mappings
    canonical_pending_event_mappings
    canonical_pending_settled_mappings
    canonical_pending_transactions
    canonical_transactions
    card_grants
    comments
    disbursements
    donations
    event_plans
    events
    fees
    hcb_codes
    hcb_codes_tags
    increase_checks
    organizer_positions
    raw_pending_stripe_transactions
    raw_stripe_transactions
    receipts
    reimbursement_expense_payouts
    reimbursement_expenses
    reimbursement_payout_holdings
    reimbursement_reports
    stripe_authorizations
    stripe_cardholders
    stripe_cards
    user_seen_at_histories
    users
  ].freeze

  def up
    # A concurrent build waits for older transactions to finish. The build's
    # lock doesn't block reads or writes, so it can wait longer than the
    # default lock timeout instead of failing the deploy.
    safety_assured { execute "SET lock_timeout = '2min'" }

    TABLES.each do |table|
      # A failed concurrent build leaves an invalid index behind, which
      # `if_not_exists` would otherwise skip. Drop it so it's rebuilt.
      if index_exists?(table, :updated_at, valid: false)
        remove_index table, :updated_at, algorithm: :concurrently
      end

      add_index table, :updated_at, algorithm: :concurrently, if_not_exists: true
    end
  end

  def down
    TABLES.each do |table|
      remove_index table, :updated_at, name: "index_#{table}_on_updated_at", algorithm: :concurrently, if_exists: true
    end
  end

end
