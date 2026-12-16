# frozen_string_literal: true

Payroll::InvoicePolicy = Authz::PunditFacade.for(Authz::Payroll::InvoicePolicy)
