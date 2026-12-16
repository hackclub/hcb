# frozen_string_literal: true

Event::AffiliationPolicy = Authz::PunditFacade.for(Authz::Event::AffiliationPolicy)
