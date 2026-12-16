# frozen_string_literal: true

require "rails_helper"

RSpec.describe OrganizerPositionDeletionRequestPolicy, type: :policy do
  # Callers ask index? about the class; the rest about a request.
  authz_equivalence(asks: { "requests" => %i[index?] }) do |event, user|
    other = create(:organizer_position, event:, user: create(:user), role: :member)
    reviewed = create(:organizer_position, event:, user: create(:user), role: :member)
    OrganizerPositionDeletionRequest.create!(organizer_position: reviewed, submitted_by: create(:user), reason: "Left the team")

    records = {
      "requests"                                => OrganizerPositionDeletionRequest,
      "for someone else"                        => OrganizerPositionDeletionRequest.new(organizer_position: other),
      "for someone else, with one under review" => OrganizerPositionDeletionRequest.new(organizer_position: reviewed),
      "for someone on another org"              => OrganizerPositionDeletionRequest.new(organizer_position: create(:organizer_position, role: :member)),
    }
    own = user && OrganizerPosition.find_by(event:, user:)
    records["for the persona"] = OrganizerPositionDeletionRequest.new(organizer_position: own) if own
    records
  end
end
