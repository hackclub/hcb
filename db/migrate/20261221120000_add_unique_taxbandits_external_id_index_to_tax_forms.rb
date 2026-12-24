# frozen_string_literal: true

# external_id holds the TaxBandits PayeeRef of a form's certificate, and a
# certificate belongs to at most one live form. This is what keeps a form sent
# from TaxBandits from being imported twice.
class AddUniqueTaxbanditsExternalIdIndexToTaxForms < ActiveRecord::Migration[8.1]
  disable_ddl_transaction!

  def change
    add_index :tax_forms, :external_id,
              unique: true,
              where: "external_service = 'taxbandits' AND aasm_state <> 'discarded' AND deleted_at IS NULL",
              name: "index_tax_forms_unique_live_taxbandits_external_id",
              algorithm: :concurrently
  end

end
