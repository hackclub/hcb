# frozen_string_literal: true

Column::AccountNumberPolicy = Authz::PunditFacade.for(Authz::Column::AccountNumberPolicy)
