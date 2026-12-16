# frozen_string_literal: true

require "rails_helper"

RSpec.describe OrganizerPositionInvite::LinkPolicy, type: :policy do
  authz_equivalence(uncovered: { show?: "anyone with an invite link may open it" }) do |event|
    {
      "a link on the org" => OrganizerPositionInvite::Link.new(event:, creator: create(:user)),
      # Without an org nobody holds a role, so only the staff check is left.
      "a link on no org"  => OrganizerPositionInvite::Link.new(creator: create(:user)),
    }
  end
end
