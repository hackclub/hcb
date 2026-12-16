# frozen_string_literal: true

Api::CheckPolicy = Authz::PunditFacade.for(Authz::Api::CheckPolicy, base: Api::ApplicationPolicy)
