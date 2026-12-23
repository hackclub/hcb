# frozen_string_literal: true

# TaxBandits' webhook finds the form to sync by `external_service` and
# `external_id` (TaxBandits' submission ID). Without an index, each webhook
# needs a sequential scan of the table.
class AddExternalIdIndexToTaxForms < ActiveRecord::Migration[8.1]
  disable_ddl_transaction!

  def up
    # A concurrent build waits for older transactions to finish. The build's
    # lock doesn't block reads or writes, so it can wait longer than the
    # default lock timeout instead of failing the deploy.
    safety_assured { execute "SET lock_timeout = '2min'" }

    # A failed concurrent build leaves an invalid index behind, which
    # `if_not_exists` would otherwise skip. Drop it so it's rebuilt.
    if index_exists?(:tax_forms, [:external_service, :external_id], valid: false)
      remove_index :tax_forms, [:external_service, :external_id], algorithm: :concurrently
    end

    # TaxbanditsController#webhook, when a form's status changes at TaxBandits
    add_index :tax_forms, [:external_service, :external_id], algorithm: :concurrently, if_not_exists: true
  end

  def down
    remove_index :tax_forms, [:external_service, :external_id], algorithm: :concurrently, if_exists: true
  end

end
