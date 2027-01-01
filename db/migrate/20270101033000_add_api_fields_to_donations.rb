# frozen_string_literal: true

# `deposited_at` and `refunded_at` are filled in by AASM from here on. They stay
# null for donations that reached those states earlier.
# `payment_method_details` is filled in for earlier donations by
# Maintenance::BackfillDonationPaymentMethodsTask.
class AddApiFieldsToDonations < ActiveRecord::Migration[8.1]
  disable_ddl_transaction!

  def up
    add_column :donations, :payment_method_details, :jsonb, if_not_exists: true
    add_column :donations, :deposited_at, :datetime, if_not_exists: true
    add_column :donations, :refunded_at, :datetime, if_not_exists: true

    # A failed concurrent build leaves an invalid index behind, which
    # `if_not_exists` would otherwise skip. Drop it so it's rebuilt.
    if index_exists?(:donations, [:event_id, :created_at, :id], valid: false)
      remove_index :donations, [:event_id, :created_at, :id], algorithm: :concurrently
    end

    add_index :donations, [:event_id, :created_at, :id], algorithm: :concurrently, if_not_exists: true
  end

  def down
    remove_index :donations, [:event_id, :created_at, :id], algorithm: :concurrently, if_exists: true

    remove_column :donations, :refunded_at, if_exists: true
    remove_column :donations, :deposited_at, if_exists: true
    remove_column :donations, :payment_method_details, if_exists: true
  end

end
