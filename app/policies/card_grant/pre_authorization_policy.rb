# frozen_string_literal: true

CardGrant::PreAuthorizationPolicy = Authz::PunditFacade.for(Authz::CardGrant::PreAuthorizationPolicy)
