# frozen_string_literal: true

Doorkeeper::DeviceAuthorizationGrant.configure do
  # Minimum device code polling interval expected from the client, expressed in seconds.
  # device_code_polling_interval 5

  # Device code expiration time, in seconds.
  # device_code_expires_in 300

  # Customizable reference to the DeviceGrant model.
  # device_grant_class 'Doorkeeper::DeviceAuthorizationGrant::DeviceGrant'

  # Reference to a model (or class) for user code generation.
  #
  # It must implement a `.generate` method, which can be invoked without
  # arguments, to obtain a String user code value.
  #
  # user_code_generator 'Doorkeeper::DeviceAuthorizationGrant::OAuth::Helpers::UserCode'

  # A Proc returning the end-user verification URI on the authorization server.
  verification_uri ->(host_name) do
    "#{host_name}/api/v4/oauth/device"
  end

  # A Proc returning the verification URI that includes the "user_code"
  # (or other information with the same function as the "user_code"), which is
  # designed for non-textual transmission. This is optional, so the Proc can
  # also return `nil`.
  #
  # verification_uri_complete ->(verification_uri, host_name, device_grant) do
  #   "#{verification_uri}?user_code=#{CGI.escape(device_grant.user_code)}"
  # end
end

# Doorkeeper checks an application's scopes and allowed grant flows on its own
# requests, but this gem checks neither when a device asks for a code. Without
# these, a public application (no secret needed) could ask for any scope, and
# the user would approve it on the gem's bare code page.
Doorkeeper::DeviceAuthorizationGrant::OAuth::DeviceAuthorizationRequest.class_eval do
  validate :grant_flow, error: :unauthorized_client
  validate :scopes, error: :invalid_scope

  private

  def validate_grant_flow
    Doorkeeper.config.allow_grant_flow_for_client?("device_code", client.application)
  end

  def validate_scopes
    return false if scopes.include?(AdminMcpController::SCOPE)

    return true if scopes.blank? && client.application.scopes.blank?

    Doorkeeper::OAuth::Helpers::ScopeChecker.valid?(
      scope_str: scopes.to_s,
      server_scopes: server.scopes,
      app_scopes: client.application.scopes
    )
  end
end
