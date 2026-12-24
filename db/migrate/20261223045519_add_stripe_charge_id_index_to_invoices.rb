# frozen_string_literal: true

# Stripe's refund and dispute webhooks and the staff charge lookup find an
# invoice by its Stripe charge ID. Without an index, each lookup scans the table.
class AddStripeChargeIdIndexToInvoices < ActiveRecord::Migration[8.1]
  disable_ddl_transaction!

  def up
    # A concurrent build waits for older transactions to finish. The build's
    # lock doesn't block reads or writes, so it can wait longer than the
    # default lock timeout instead of failing the deploy.
    safety_assured { execute "SET lock_timeout = '2min'" }

    # A failed concurrent build leaves an invalid index behind, which
    # `if_not_exists` would otherwise skip. Drop it so it's rebuilt.
    if index_exists?(:invoices, :stripe_charge_id, valid: false)
      remove_index :invoices, :stripe_charge_id, algorithm: :concurrently
    end

    # StripeController's charge webhooks and StaticPagesController#stripe_charge_lookup
    add_index :invoices, :stripe_charge_id, algorithm: :concurrently, if_not_exists: true
  end

  def down
    remove_index :invoices, :stripe_charge_id, algorithm: :concurrently, if_exists: true
  end

end
