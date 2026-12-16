# frozen_string_literal: true

Api::DisbursementPolicy = Authz::PunditFacade.for(Authz::Api::DisbursementPolicy, base: Api::ApplicationPolicy)
