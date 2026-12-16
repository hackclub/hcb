# frozen_string_literal: true

Employee::PaymentPolicy = Authz::PunditFacade.for(Authz::Employee::PaymentPolicy)
