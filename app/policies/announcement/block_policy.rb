# frozen_string_literal: true

Announcement::BlockPolicy = Authz::PunditFacade.for(Authz::Announcement::BlockPolicy)
