# frozen_string_literal: true

Api::InvoicePolicy = Authz::PunditFacade.for(Authz::Api::InvoicePolicy, base: Api::ApplicationPolicy)
