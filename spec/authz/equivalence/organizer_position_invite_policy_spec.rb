# frozen_string_literal: true

require "rails_helper"

RSpec.describe OrganizerPositionInvitePolicy, type: :policy do
  authz_equivalence do |event, user|
    other = create(:user)
    records = {
      "to someone else"         => OrganizerPositionInvite.new(event:, user: other, sender: other),
      "to someone else, signee" => OrganizerPositionInvite.new(event:, user: other, sender: other, is_signee: true),
      "on no org"               => OrganizerPositionInvite.new(user: other, sender: other),
    }
    records["to the persona"] = OrganizerPositionInvite.new(event:, user:, sender: other) if user
    records
  end
end
