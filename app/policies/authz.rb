# frozen_string_literal: true

module Authz
  # Checks for code outside controllers:
  #
  #   Authz.for(user).allowed_to?(:show?, event)
  #   Authz.for(nil).authorize!(org, to: :show?, namespace: Authz::Api)
  def self.for(user, api: nil) = Checker.new(user:, api:)

  # Pundit's user (a User, nil or ApiAdminContext) as Authz context.
  def self.context_from_pundit(pundit_user)
    if pundit_user.is_a?(::ApiAdminContext)
      { user: pundit_user.principal, api: pundit_user.api_access }
    else
      { user: pundit_user, api: nil }
    end
  end
end
