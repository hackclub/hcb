# frozen_string_literal: true

Governance::Admin::Transfer::LimitPolicy = Authz::PunditFacade.for(Authz::Governance::Admin::Transfer::LimitPolicy)
