# frozen_string_literal: true

# Per-user metrics, search and the admin ledger find a user's card
# transactions by `stripe_transaction->>'cardholder'` (the Stripe cardholder
# id). Nothing indexes it, so each metric scans the whole table per user.
class AddCardholderIndexToRawStripeTransactions < ActiveRecord::Migration[8.1]
  disable_ddl_transaction!

  def up
    # A concurrent build waits for older transactions to finish. The build's
    # lock doesn't block reads or writes, so it can wait longer than the
    # default lock timeout instead of failing the deploy.
    safety_assured { execute "SET lock_timeout = '2min'" }

    # A failed concurrent build leaves an invalid index behind, which
    # `if_not_exists` would otherwise skip. Drop it so it's rebuilt.
    if index_exists?(:raw_stripe_transactions, name: "index_raw_stripe_transactions_on_cardholder", valid: false)
      remove_index :raw_stripe_transactions, name: "index_raw_stripe_transactions_on_cardholder", algorithm: :concurrently
    end

    # Metric::User spending metrics, SearchService::Engine::Transactions and AdminController#ledger
    add_index :raw_stripe_transactions,
              "(stripe_transaction ->> 'cardholder')",
              name: "index_raw_stripe_transactions_on_cardholder",
              algorithm: :concurrently, if_not_exists: true
  end

  def down
    remove_index :raw_stripe_transactions, name: "index_raw_stripe_transactions_on_cardholder", algorithm: :concurrently, if_exists: true
  end

end
