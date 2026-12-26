# frozen_string_literal: true

# TaxBandits ignores case in PayeeRefs (Tax::Form#external_id), so two live forms
# whose PayeeRefs differ only by case would share a certificate.
#
# This fails if any live forms still collide. Give them new PayeeRefs first.
class MakeUniqueTaxbanditsExternalIdIndexCaseInsensitive < ActiveRecord::Migration[8.1]
  disable_ddl_transaction!

  OLD_INDEX = "index_tax_forms_unique_live_taxbandits_external_id"
  NEW_INDEX = "index_tax_forms_unique_live_taxbandits_lower_external_id"
  LIVE_TAXBANDITS_FORMS = "external_service = 'taxbandits' AND aasm_state <> 'discarded' AND deleted_at IS NULL"

  def up
    replace_index "lower(external_id)", name: NEW_INDEX, replacing: OLD_INDEX
  end

  def down
    replace_index :external_id, name: OLD_INDEX, replacing: NEW_INDEX
  end

  private

  def replace_index(column, name:, replacing:)
    # A failed concurrent build leaves an invalid index behind, which
    # `if_not_exists` would otherwise skip. Drop it so it's rebuilt.
    if index_exists?(:tax_forms, nil, name:, valid: false)
      remove_index :tax_forms, name:, algorithm: :concurrently
    end

    add_index :tax_forms, column, unique: true, where: LIVE_TAXBANDITS_FORMS, name:, algorithm: :concurrently, if_not_exists: true

    # Last, so that uniqueness is enforced throughout.
    remove_index :tax_forms, name: replacing, algorithm: :concurrently, if_exists: true
  end

end
