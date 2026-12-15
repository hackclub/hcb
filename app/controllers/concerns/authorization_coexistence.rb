# frozen_string_literal: true

# Pundit and Action Policy side by side. Include after both gems' controller
# modules so this verify_authorized wins.
module AuthorizationCoexistence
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

  # Either gem's check or skip counts. Remove with Pundit.
  def verify_authorized
    return if pundit_policy_authorized? || authorize_count.positive? || verify_authorized_skipped

    raise Pundit::AuthorizationNotPerformedError, self.class
  end
end
