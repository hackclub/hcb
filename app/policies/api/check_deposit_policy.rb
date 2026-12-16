# frozen_string_literal: true

Api::CheckDepositPolicy = Authz::PunditFacade.for(Authz::Api::CheckDepositPolicy, base: Api::ApplicationPolicy)
