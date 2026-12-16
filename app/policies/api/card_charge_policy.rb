# frozen_string_literal: true

Api::CardChargePolicy = Authz::PunditFacade.for(Authz::Api::CardChargePolicy, base: Api::ApplicationPolicy)
