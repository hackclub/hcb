# frozen_string_literal: true

StripeCard::PersonalizationDesignPolicy = Authz::PunditFacade.for(Authz::StripeCard::PersonalizationDesignPolicy)
