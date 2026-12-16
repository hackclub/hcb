# frozen_string_literal: true

module Authz
  # authorize!, allowed_to? and authorized_scope for code outside controllers
  # (services, models, mailboxes, the v3 API). Get one with Authz.for.
  class Checker
    include ActionPolicy::Behaviour

    authorize :user
    authorize :api

    attr_reader :user, :api

    def initialize(user:, api: nil)
      @user = user
      @api = api
    end

    def authorization_namespace = Authz
    def authorization_strict_namespace = true

  end
end
