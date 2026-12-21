# frozen_string_literal: true

class ValidateTaxLegalEntityOnLegalEntities < ActiveRecord::Migration[8.1]
  def change
    validate_foreign_key :legal_entities, column: :tax_legal_entity_id
    validate_check_constraint :legal_entities, name: "legal_entities_tax_legal_entity_only_when_managed"
    validate_check_constraint :legal_entities, name: "legal_entities_tax_legal_entity_not_self"
  end

end
