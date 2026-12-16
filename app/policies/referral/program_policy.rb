# frozen_string_literal: true

Referral::ProgramPolicy = Authz::PunditFacade.for(Authz::Referral::ProgramPolicy)
