# frozen_string_literal: true

Api::ReimbursedExpensePolicy = Authz::PunditFacade.for(Authz::Api::ReimbursedExpensePolicy, base: Api::ApplicationPolicy)
