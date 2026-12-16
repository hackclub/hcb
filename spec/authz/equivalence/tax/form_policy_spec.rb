# frozen_string_literal: true

require "rails_helper"

RSpec.describe Tax::FormPolicy, type: :policy do
  form_rules = %i[show? electronic_consent? completed? update_electronic_consent? create_legal_entity? switch_legal_entity? discard? download?]

  # Callers ask create? about the legal entity, and the rest about a form.
  authz_equivalence(asks: {
                      "someone else's entity" => %i[create?], "the persona's entity" => %i[create?],
                      "managed entity, for the persona" => %i[create?],
                      "someone else's form" => form_rules, "the persona's form" => form_rules,
                      "managed form, for the persona" => form_rules,
                    }) do |event, user|
    other = create(:legal_entity_user).legal_entity
    records = { "someone else's entity" => other, "someone else's form" => Tax::Form.new(legal_entity: other) }
    if user
      mine = create(:legal_entity_user, user:).legal_entity
      records["the persona's entity"] = mine
      records["the persona's form"] = Tax::Form.new(legal_entity: mine)
      # An entity an org manages has no users.
      managed = create(:legal_entity, managing_event_id: event.id).tap do
        create(:payee, event:, legal_entity: it, email: user.email)
      end
      records["managed entity, for the persona"] = managed
      records["managed form, for the persona"] = Tax::Form.new(legal_entity: managed)
    end
    records
  end
end
