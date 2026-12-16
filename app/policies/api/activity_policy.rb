# frozen_string_literal: true

Api::ActivityPolicy = Authz::PunditFacade.for(Authz::Api::ActivityPolicy, base: Api::ApplicationPolicy)
