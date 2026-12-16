# frozen_string_literal: true

LegalEntity::PayoutMethodPolicy = Authz::PunditFacade.for(Authz::LegalEntity::PayoutMethodPolicy)
