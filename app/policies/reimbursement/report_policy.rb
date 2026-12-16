# frozen_string_literal: true

Reimbursement::ReportPolicy = Authz::PunditFacade.for(Authz::Reimbursement::ReportPolicy)
