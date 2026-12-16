# frozen_string_literal: true

Api::HcbFeePolicy = Authz::PunditFacade.for(Authz::Api::HcbFeePolicy, base: Api::ApplicationPolicy)
