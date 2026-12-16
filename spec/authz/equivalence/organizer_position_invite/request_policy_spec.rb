# frozen_string_literal: true

require "rails_helper"

RSpec.describe OrganizerPositionInvite::RequestPolicy, type: :policy do
  authz_equivalence do |event, user|
    link = OrganizerPositionInvite::Link.create!(event:, creator: create(:user))
    deactivated = OrganizerPositionInvite::Link.create!(event:, creator: create(:user), deactivated_at: Time.current)
    other = create(:user)

    records = { "someone else's" => OrganizerPositionInvite::Request.new(link:, requester: other) }
    if user
      records["the persona's"] = OrganizerPositionInvite::Request.new(link:, requester: user)
      records["the persona's, on a deactivated link"] = OrganizerPositionInvite::Request.new(link: deactivated, requester: user)
    end
    records
  end
end
