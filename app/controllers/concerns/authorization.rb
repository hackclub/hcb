# frozen_string_literal: true

# Action Policy setup shared by the web and v4 API controllers.
module Authorization
  extend ActiveSupport::Concern

  included do
    authorize :user, through: :current_user
  end

  # A second guard: the lookup chain (config/initializers/action_policy.rb)
  # also keeps every lookup in Authz.
  def authorization_namespace = Authz
  def authorization_strict_namespace = true

  # Action Policy counts only a check that passes. Count a denial too, so an
  # action that rescues one (`rescue Authz::NotAuthorized`) still passes
  # verify_authorized.
  def authorize!(...)
    super
  rescue ActionPolicy::Unauthorized
    self.authorize_count += 1
    raise
  end
end
