# frozen_string_literal: true

Api::AchTransferPolicy = Authz::PunditFacade.for(Authz::Api::AchTransferPolicy, base: Api::ApplicationPolicy)
