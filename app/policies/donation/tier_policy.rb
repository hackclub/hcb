# frozen_string_literal: true

Donation::TierPolicy = Authz::PunditFacade.for(Authz::Donation::TierPolicy)
