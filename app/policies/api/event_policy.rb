# frozen_string_literal: true

Api::EventPolicy = Authz::PunditFacade.for(Authz::Api::EventPolicy, base: Api::ApplicationPolicy)
