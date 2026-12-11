# frozen_string_literal: true

class AddLegalEntityToLedgersOwnerRules < ActiveRecord::Migration[8.1]
  OLD_RULES = <<~SQL.squish
    ("primary" IS TRUE AND (
      (event_id IS NOT NULL AND card_grant_id IS NULL) OR
      (event_id IS NULL AND card_grant_id IS NOT NULL)
    )) OR
    ("primary" IS FALSE AND event_id IS NULL AND card_grant_id IS NULL)
  SQL

  # A primary ledger has exactly one owner; a non-primary ledger has none.
  NEW_RULES = <<~SQL.squish
    ("primary" IS TRUE AND num_nonnulls(event_id, card_grant_id, legal_entity_id) = 1) OR
    ("primary" IS FALSE AND num_nonnulls(event_id, card_grant_id, legal_entity_id) = 0)
  SQL

  def up
    add_check_constraint :ledgers, NEW_RULES, name: "ledgers_owner_rules_v2", validate: false
    # The old rules reject a primary ledger owned by a legal entity.
    remove_check_constraint :ledgers, name: "ledgers_owner_rules"
  end

  def down
    add_check_constraint :ledgers, OLD_RULES, name: "ledgers_owner_rules", validate: false
    remove_check_constraint :ledgers, name: "ledgers_owner_rules_v2"
    validate_check_constraint :ledgers, name: "ledgers_owner_rules"
  end

end
