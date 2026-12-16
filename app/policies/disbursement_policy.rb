# frozen_string_literal: true

DisbursementPolicy = Authz::PunditFacade.for(Authz::DisbursementPolicy) do
  def can_send?(role: :manager) = authz.can_send?(role:)
  def can_receive?(role: :manager) = authz.can_receive?(role:)

  private

  def authz = self.class.authz_class.new(record, **Authz.context_from_pundit(user))
end
