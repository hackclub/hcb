# frozen_string_literal: true

# AASM fills in both timestamps from here on. Maintenance::BackfillInvoicePaidAtTask
# fills in `paid_v2_at` for invoices paid earlier. `refunded_v2_at` stays null for
# invoices refunded earlier.
class AddApiFieldsToInvoices < ActiveRecord::Migration[8.1]
  disable_ddl_transaction!

  def up
    add_column :invoices, :paid_v2_at, :datetime, if_not_exists: true
    add_column :invoices, :refunded_v2_at, :datetime, if_not_exists: true

    # A failed concurrent build leaves an invalid index behind, which
    # `if_not_exists` would otherwise skip. Drop it so it's rebuilt.
    if index_exists?(:invoices, [:sponsor_id, :created_at, :id], valid: false)
      remove_index :invoices, [:sponsor_id, :created_at, :id], algorithm: :concurrently
    end

    add_index :invoices, [:sponsor_id, :created_at, :id], algorithm: :concurrently, if_not_exists: true
  end

  def down
    remove_index :invoices, [:sponsor_id, :created_at, :id], algorithm: :concurrently, if_exists: true

    remove_column :invoices, :refunded_v2_at, if_exists: true
    remove_column :invoices, :paid_v2_at, if_exists: true
  end

end
