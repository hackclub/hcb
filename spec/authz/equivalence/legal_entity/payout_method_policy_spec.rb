# frozen_string_literal: true

require "rails_helper"

RSpec.describe LegalEntity::PayoutMethodPolicy, type: :policy do
  authz_equivalence do |event, user|
    records = { "someone else's" => LegalEntity::PayoutMethod.new(legal_entity: create(:legal_entity_user).legal_entity) }
    if user
      records["the persona's"] = LegalEntity::PayoutMethod.new(legal_entity: create(:legal_entity_user, user:).legal_entity)
      # An entity an org manages has no users.
      managed = create(:legal_entity, managing_event_id: event.id).tap do
        create(:payee, event:, legal_entity: it, email: user.email)
      end
      records["managed, for the persona"] = LegalEntity::PayoutMethod.new(legal_entity: managed)
    end
    records
  end
end
