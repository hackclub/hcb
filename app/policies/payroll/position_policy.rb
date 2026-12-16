# frozen_string_literal: true

Payroll::PositionPolicy = Authz::PunditFacade.for(Authz::Payroll::PositionPolicy)
