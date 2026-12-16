# frozen_string_literal: true

User::EmailUpdatePolicy = Authz::PunditFacade.for(Authz::User::EmailUpdatePolicy)
