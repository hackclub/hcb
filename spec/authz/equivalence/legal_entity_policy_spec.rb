# frozen_string_literal: true

require "rails_helper"

RSpec.describe LegalEntityPolicy, type: :policy do
  authz_equivalence do |event, user|
    records = { "someone else's" => create(:legal_entity_user).legal_entity }
    if user
      records["the persona's"] = create(:legal_entity_user, user:).legal_entity
      # A managed entity's only email is its payee's.
      records["managed, for the persona"] = create(:legal_entity, managing_event_id: event.id).tap do
        create(:payee, event:, legal_entity: it, email: user.email)
      end
    end
    records
  end
end
