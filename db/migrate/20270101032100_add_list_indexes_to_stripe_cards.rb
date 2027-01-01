# frozen_string_literal: true

# For listing an organization's or a cardholder's cards a page at a time,
# ordered by when they were created.
class AddListIndexesToStripeCards < ActiveRecord::Migration[8.1]
  disable_ddl_transaction!

  INDEXES = [
    [:event_id, :created_at, :id],
    [:stripe_cardholder_id, :created_at, :id]
  ].freeze

  def up
    # A concurrent build waits for older transactions to finish. The build's
    # lock doesn't block reads or writes, so it can wait longer than the
    # default lock timeout instead of failing the deploy.
    safety_assured { execute "SET lock_timeout = '2min'" }

    INDEXES.each do |columns|
      # A failed concurrent build leaves an invalid index behind, which
      # `if_not_exists` would otherwise skip. Drop it so it's rebuilt.
      if index_exists?(:stripe_cards, columns, valid: false)
        remove_index :stripe_cards, columns, algorithm: :concurrently
      end

      add_index :stripe_cards, columns, algorithm: :concurrently, if_not_exists: true
    end
  end

  def down
    INDEXES.each do |columns|
      remove_index :stripe_cards, columns, algorithm: :concurrently, if_exists: true
    end
  end

end
