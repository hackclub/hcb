# frozen_string_literal: true

require "rails_helper"

RSpec.describe OrganizerPositionPolicy, type: :policy do
  authz_equivalence do |event, user|
    other = create(:user)
    records = {
      "someone else's"         => OrganizerPosition.new(event:, user: other, role: :member),
      "someone else's, signee" => OrganizerPosition.new(event:, user: other, role: :manager, is_signee: true),
    }
    if user
      records["the persona's"] = OrganizerPosition.find_by(event:, user:) || OrganizerPosition.new(event:, user:, role: :member)

      signed = authz_org
      create(:organizer_position, event: signed, user:, role: :manager, is_signee: true)
      records["someone else's, on an org the persona signed for"] = OrganizerPosition.new(event: signed, user: other, role: :member)
    end
    records
  end
end
