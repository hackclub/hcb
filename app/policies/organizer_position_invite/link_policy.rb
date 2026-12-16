# frozen_string_literal: true

OrganizerPositionInvite::LinkPolicy = Authz::PunditFacade.for(Authz::OrganizerPositionInvite::LinkPolicy)
