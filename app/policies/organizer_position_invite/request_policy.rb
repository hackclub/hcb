# frozen_string_literal: true

OrganizerPositionInvite::RequestPolicy = Authz::PunditFacade.for(Authz::OrganizerPositionInvite::RequestPolicy)
