# frozen_string_literal: true

module Maintenance
  # When this finishes, `collection` must be empty before `public_token` can be
  # made NOT NULL and unique.
  class BackfillOrganizerPositionInviteLinkPublicTokensTask < MaintenanceTasks::Task
    def collection
      OrganizerPositionInvite::Link.where(public_token: nil)
    end

    def process(link)
      link.update_columns(public_token: OrganizerPositionInvite::Link.generate_public_token)
    end

  end
end
