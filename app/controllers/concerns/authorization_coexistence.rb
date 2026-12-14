# frozen_string_literal: true

# Lets a controller use Pundit and Action Policy side by side while policies
# move to app/policies/authz. Include it after both Pundit::Authorization and
# ActionPolicy::Controller (Rails includes the latter in ActionController::Base;
# API controllers include it themselves), so its verify_authorized wins.
module AuthorizationCoexistence
  extend ActiveSupport::Concern

  included do
    authorize :user, through: :current_user
  end

  # Action Policy looks up policies in Authz only, never the Pundit classes.
  def authorization_namespace = Authz
  def authorization_strict_namespace = true

  # Both gems define verify_authorized. During the move, either gem's check
  # (or either gem's skip) counts.
  def verify_authorized
    return if pundit_policy_authorized? || authorize_count.positive? || verify_authorized_skipped

    raise Pundit::AuthorizationNotPerformedError, self.class
  end
end
