# frozen_string_literal: true

class AddTaxLegalEntityToLegalEntities < ActiveRecord::Migration[8.1]
  disable_ddl_transaction!

  def change
    add_reference :legal_entities, :tax_legal_entity, index: { algorithm: :concurrently }
    add_foreign_key :legal_entities, :legal_entities, column: :tax_legal_entity_id, validate: false

    # Only a managed legal entity defers its tax information to another entity.
    add_check_constraint :legal_entities, "tax_legal_entity_id IS NULL OR managing_event_id IS NOT NULL", name: "legal_entities_tax_legal_entity_only_when_managed", validate: false
    add_check_constraint :legal_entities, "tax_legal_entity_id IS NULL OR tax_legal_entity_id <> id", name: "legal_entities_tax_legal_entity_not_self", validate: false
  end

end
