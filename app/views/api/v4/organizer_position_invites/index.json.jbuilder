# frozen_string_literal: true

pagination_metadata(json)
json.data @invitations, partial: "api/v4/organizer_position_invites/organizer_position_invite", as: :invitation
