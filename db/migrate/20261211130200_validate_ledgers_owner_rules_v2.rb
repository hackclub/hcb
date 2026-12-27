# frozen_string_literal: true

class ValidateLedgersOwnerRulesV2 < ActiveRecord::Migration[8.1]
  def change
    validate_check_constraint :ledgers, name: "ledgers_owner_rules_v2"
  end

end
