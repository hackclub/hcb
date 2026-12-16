# frozen_string_literal: true

Ledger::ItemPolicy = Authz::PunditFacade.for(Authz::Ledger::ItemPolicy) do
  def toggle_tag?(tag = nil) = authz.toggle_tag?(tag)

  private

  def authz = self.class.authz_class.new(record, **Authz.context_from_pundit(user))
end
