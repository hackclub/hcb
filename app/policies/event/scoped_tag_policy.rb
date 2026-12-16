# frozen_string_literal: true

Event::ScopedTagPolicy = Authz::PunditFacade.for(Authz::Event::ScopedTagPolicy)
