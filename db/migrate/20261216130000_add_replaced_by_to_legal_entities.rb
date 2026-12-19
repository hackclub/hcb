# frozen_string_literal: true

class AddReplacedByToLegalEntities < ActiveRecord::Migration[8.1]
  disable_ddl_transaction!

  def change
    add_reference :legal_entities, :replaced_by, index: { algorithm: :concurrently }
    add_foreign_key :legal_entities, :legal_entities, column: :replaced_by_id, validate: false
    add_check_constraint :legal_entities, "replaced_by_id IS NULL OR replaced_by_id <> id", name: "legal_entities_replaced_by_not_self", validate: false
  end

end
