# frozen_string_literal: true

require "rails_helper"

RSpec.describe OrganizerPositionDeletionRequestPolicy, type: :policy do
  # Callers ask index?, close? and open? about the class; the rest about a request.
  authz_equivalence(asks: { "requests" => %i[index? close? open?] }) do |event, user|
    other = create(:organizer_position, event:, user: create(:user), role: :member)
    reviewed = create(:organizer_position, event:, user: create(:user), role: :member)
    OrganizerPositionDeletionRequest.create!(organizer_position: reviewed, submitted_by: create(:user), reason: "Left the team")
    # Only requests still under review block another one.
    closed = create(:organizer_position, event:, user: create(:user), role: :member)
    OrganizerPositionDeletionRequest.create!(organizer_position: closed, submitted_by: create(:user), reason: "Left the team", closed_at: Time.current)
    # A removed position isn't among the org's positions any more, so a
    # manager can't ask again, and the person removed is no longer in the org.
    removed = create(:organizer_position, event:, user: create(:user), role: :member).tap(&:destroy)

    records = {
      "requests"                                => OrganizerPositionDeletionRequest,
      "for someone else"                        => OrganizerPositionDeletionRequest.new(organizer_position: other),
      "for someone else, with one under review" => OrganizerPositionDeletionRequest.new(organizer_position: reviewed),
      "for someone else, with a closed one"     => OrganizerPositionDeletionRequest.new(organizer_position: closed),
      "for someone already removed"             => OrganizerPositionDeletionRequest.new(organizer_position: removed),
      "for someone on another org"              => OrganizerPositionDeletionRequest.new(organizer_position: create(:organizer_position, role: :member)),
    }
    own = user && OrganizerPosition.find_by(event:, user:)
    records["for the persona"] = OrganizerPositionDeletionRequest.new(organizer_position: own) if own
    if user
      # The persona's own position, with a request under review.
      elsewhere = create(:organizer_position, event: authz_org, user:, role: :member)
      OrganizerPositionDeletionRequest.create!(organizer_position: elsewhere, submitted_by: create(:user), reason: "Left the team")
      records["for the persona, with one under review"] = OrganizerPositionDeletionRequest.new(organizer_position: elsewhere)

      gone = create(:organizer_position, event: authz_org, user:, role: :member).tap(&:destroy)
      records["for the persona, already removed"] = OrganizerPositionDeletionRequest.new(organizer_position: gone)
    end
    records
  end
end
