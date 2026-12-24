# frozen_string_literal: true

# Stripe's personalization design webhooks and StripeCard#sync_from_stripe! find
# a design by its Stripe ID (`WHERE stripe_id = ?`). Without an index, each
# lookup scans the table.
class AddStripeIdIndexToStripeCardPersonalizationDesigns < ActiveRecord::Migration[8.1]
  disable_ddl_transaction!

  def up
    # A concurrent build waits for older transactions to finish. The build's
    # lock doesn't block reads or writes, so it can wait longer than the
    # default lock timeout instead of failing the deploy.
    safety_assured { execute "SET lock_timeout = '2min'" }

    # A failed concurrent build leaves an invalid index behind, which
    # `if_not_exists` would otherwise skip. Drop it so it's rebuilt.
    if index_exists?(:stripe_card_personalization_designs, :stripe_id, valid: false)
      remove_index :stripe_card_personalization_designs, :stripe_id, algorithm: :concurrently
    end

    # StripeController's design webhooks and StripeCard#sync_from_stripe!
    add_index :stripe_card_personalization_designs, :stripe_id, algorithm: :concurrently, if_not_exists: true
  end

  def down
    remove_index :stripe_card_personalization_designs, :stripe_id, algorithm: :concurrently, if_exists: true
  end

end
