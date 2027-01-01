# frozen_string_literal: true

module Maintenance
  # Links made before tokens were shared with their hashid in the URL, so that
  # becomes their token and those URLs keep working.
  #
  # When this finishes, `collection` must be empty before `public_token` can be
  # made NOT NULL and unique.
  class BackfillOrganizerPositionInviteLinkPublicTokensTask < MaintenanceTasks::Task
    def collection
      OrganizerPositionInvite::Link.where(public_token: nil)
    end

    def process(link)
      link.update_columns(public_token: link.hashid)
    end

  end
end
