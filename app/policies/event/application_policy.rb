# frozen_string_literal: true

Event::ApplicationPolicy = Authz::PunditFacade.for(Authz::Event::ApplicationPolicy)
