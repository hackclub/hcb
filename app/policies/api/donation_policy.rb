# frozen_string_literal: true

Api::DonationPolicy = Authz::PunditFacade.for(Authz::Api::DonationPolicy, base: Api::ApplicationPolicy)
