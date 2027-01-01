# frozen_string_literal: true

module Api
  module V5
    module Registrations
      module People
        def self.register!
          # Former members too, so that what they did keeps its author
          Authz::UserVisibility.register_source(:positions) do |user_ids, event_ids|
            OrganizerPosition.with_deleted.where(user_id: user_ids, event_id: event_ids).select(:user_id)
          end
          Authz::UserVisibility.register_source(:invite_requests) do |user_ids, event_ids|
            OrganizerPositionInvite::Request.joins(:link).where(requester_id: user_ids, organizer_position_invite_links: { event_id: event_ids }).select(:requester_id)
          end

          Search.register("user", Search::UserProvider)
        end
      end
    end
  end
end
