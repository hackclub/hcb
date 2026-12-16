# frozen_string_literal: true

Tax::FormPolicy = Authz::PunditFacade.for(Authz::Tax::FormPolicy)
