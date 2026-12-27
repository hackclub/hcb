# frozen_string_literal: true

module Authz
  # authorize!, allowed_to? and authorized_scope for code outside controllers
  # (services, models, mailboxes, the v3 API). Get one with Authz.for.
  class Checker
    include ActionPolicy::Behaviour

    authorize :user
    authorize :api
    authorize :user_session

    attr_reader :user, :api, :user_session

    def initialize(user:, api: nil, user_session: nil)
      @user = user
      @api = api
      @user_session = user_session
    end

    def authorization_namespace = nil
    def authorization_strict_namespace = true

  end
end
