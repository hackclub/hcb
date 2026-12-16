# frozen_string_literal: true

Contract::PartyPolicy = Authz::PunditFacade.for(Authz::Contract::PartyPolicy)
