# frozen_string_literal: true

Api::WirePolicy = Authz::PunditFacade.for(Authz::Api::WirePolicy, base: Api::ApplicationPolicy)
