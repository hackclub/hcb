# frozen_string_literal: true

# Pundit and Action Policy side by side. Include after both gems' controller
# modules so this verify_authorized wins.
module AuthorizationCoexistence
  extend ActiveSupport::Concern

  included do
    authorize :user, through: :current_user
  end

  def authorization_namespace = Authz
  def authorization_strict_namespace = true

  # Either gem's check or skip counts.
  def verify_authorized
    return if pundit_policy_authorized? || authorize_count.positive? || verify_authorized_skipped

    raise Pundit::AuthorizationNotPerformedError, self.class
  end
end
