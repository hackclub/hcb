# frozen_string_literal: true

Api::StripeCardPolicy = Authz::PunditFacade.for(Authz::Api::StripeCardPolicy, base: Api::ApplicationPolicy)
