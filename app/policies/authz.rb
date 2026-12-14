# frozen_string_literal: true

# Action Policy policies. Pundit policies in app/policies move here one at a
# time; Authz::PunditFacade keeps their old callers working meanwhile.
module Authz
  # Turns what Pundit hands a policy (a User, nil, or the v4 API's
  # ApiAdminContext) into Authz policy context.
  def self.context_from_pundit(pundit_user)
    if pundit_user.is_a?(::ApiAdminContext)
      { user: pundit_user.principal, api: pundit_user.api_access }
    else
      { user: pundit_user, api: nil }
    end
  end
end
