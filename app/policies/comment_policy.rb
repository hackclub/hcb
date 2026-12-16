# frozen_string_literal: true

CommentPolicy = Authz::PunditFacade.for(Authz::CommentPolicy) do
  def users = self.class.authz_class.new(record, **Authz.context_from_pundit(user)).users
end
