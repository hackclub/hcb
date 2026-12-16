# frozen_string_literal: true

Referral::LinkPolicy = Authz::PunditFacade.for(Authz::Referral::LinkPolicy)
