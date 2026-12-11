# frozen_string_literal: true

class AddLegalEntityToLedgers < ActiveRecord::Migration[8.1]
  disable_ddl_transaction!

  def up
    add_reference :ledgers, :legal_entity, index: { algorithm: :concurrently, if_not_exists: true }, if_not_exists: true
    add_foreign_key :ledgers, :legal_entities, validate: false, if_not_exists: true
    validate_foreign_key :ledgers, :legal_entities

    # Ensure each LegalEntity can have at most one primary ledger
    add_index :ledgers, :legal_entity_id,
              unique: true,
              where: "legal_entity_id IS NOT NULL",
              name: "index_ledgers_unique_legal_entity",
              algorithm: :concurrently,
              if_not_exists: true
  end

  def down
    remove_index :ledgers, name: "index_ledgers_unique_legal_entity", algorithm: :concurrently, if_exists: true
    remove_reference :ledgers, :legal_entity, foreign_key: true, index: true
  end

end
