# frozen_string_literal: true

require "rails_helper"

RSpec.describe Tax::FormPolicy, type: :policy do
  form_rules = %i[show? electronic_consent? completed? update_electronic_consent? create_legal_entity? switch_legal_entity? discard? download?]

  # Callers ask create? about the legal entity, and the rest about a form.
  authz_equivalence(asks: {
                      "someone else's entity" => %i[create?], "the persona's entity" => %i[create?],
                      "someone else's form" => form_rules, "the persona's form" => form_rules,
                    }) do |_event, user|
    other = create(:legal_entity_user).legal_entity
    records = { "someone else's entity" => other, "someone else's form" => Tax::Form.new(legal_entity: other) }
    if user
      mine = create(:legal_entity_user, user:).legal_entity
      records["the persona's entity"] = mine
      records["the persona's form"] = Tax::Form.new(legal_entity: mine)
    end
    records
  end
end
