# frozen_string_literal: true

Event::FollowPolicy = Authz::PunditFacade.for(Authz::Event::FollowPolicy)
