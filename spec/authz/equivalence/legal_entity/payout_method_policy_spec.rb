# frozen_string_literal: true

require "rails_helper"

RSpec.describe LegalEntity::PayoutMethodPolicy, type: :policy do
  authz_equivalence do |_event, user|
    records = { "someone else's" => LegalEntity::PayoutMethod.new(legal_entity: create(:legal_entity_user).legal_entity) }
    records["the persona's"] = LegalEntity::PayoutMethod.new(legal_entity: create(:legal_entity_user, user:).legal_entity) if user
    records
  end
end
