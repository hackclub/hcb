# frozen_string_literal: true

Reimbursement::ExpensePolicy = Authz::PunditFacade.for(Authz::Reimbursement::ExpensePolicy)
