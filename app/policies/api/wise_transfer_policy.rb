# frozen_string_literal: true

Api::WiseTransferPolicy = Authz::PunditFacade.for(Authz::Api::WiseTransferPolicy, base: Api::ApplicationPolicy)
