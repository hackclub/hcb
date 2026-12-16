# frozen_string_literal: true

Api::HcbCodePolicy = Authz::PunditFacade.for(Authz::Api::HcbCodePolicy, base: Api::ApplicationPolicy)
