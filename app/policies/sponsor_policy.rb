# frozen_string_literal: true

SponsorPolicy = Authz::PunditFacade.for(Authz::SponsorPolicy) do
  def permitted_attributes = self.class.authz_class.new(record, **Authz.context_from_pundit(user)).permitted_attributes
end
