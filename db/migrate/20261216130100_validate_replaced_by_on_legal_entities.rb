# frozen_string_literal: true

class ValidateReplacedByOnLegalEntities < ActiveRecord::Migration[8.1]
  def change
    validate_foreign_key :legal_entities, column: :replaced_by_id
    validate_check_constraint :legal_entities, name: "legal_entities_replaced_by_not_self"
  end

end
