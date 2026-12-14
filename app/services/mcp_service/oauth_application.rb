# frozen_string_literal: true

module McpService
  # The one Doorkeeper application every MCP client signs in through.
  #
  # MCP clients expect to register themselves (RFC 7591) before signing in. So
  # that doesn't leave an application behind for every user, registration
  # (McpOauthController#register) hands out this shared, public application
  # instead. It's shared, so it can't take any callback a caller asks for, or
  # anyone could register their own and receive other users' sign-ins: only
  # loopback callbacks (apps on the user's own computer, like Claude Code) and
  # the known hosted clients below are allowed. PKCE binds each sign-in to the
  # client instance that started it (see the Doorkeeper initializer).
  module OauthApplication
    UID = "hcb-mcp"
    NAME = "HCB MCP"

    # Callbacks of hosted MCP clients. Add a client's callback here to support it.
    HOSTED_REDIRECT_URIS = %w[
      https://claude.ai/api/mcp/auth_callback
      https://chatgpt.com/connector_platform_oauth_redirect
    ].freeze

    LOOPBACK_HOSTS = %w[localhost 127.0.0.1 [::1]].freeze
    MAX_REDIRECT_URIS = 50

    class TooManyRedirectUris < StandardError; end

    module_function

    def find_or_create!
      Doorkeeper::Application.create_with(
        name: NAME,
        redirect_uri: HOSTED_REDIRECT_URIS.join("\n"),
        scopes: McpController::SCOPE,
        confidential: false,
        owner: User.system_user
      ).find_or_create_by!(uid: UID)
    rescue ActiveRecord::RecordNotUnique
      retry
    end

    # The form a callback is stored in, or nil if it isn't allowed. Loopback
    # callbacks are stored without their port, since clients pick a free port
    # each time and Doorkeeper ignores the port on loopback callbacks (RFC 8252).
    def normalize_redirect_uri(value)
      return value if HOSTED_REDIRECT_URIS.include?(value)

      uri = URI.parse(value.to_s)
      return nil unless uri.scheme == "http" && LOOPBACK_HOSTS.include?(uri.host) && uri.query.nil? && uri.fragment.nil? && uri.userinfo.nil?

      uri.port = nil
      uri.to_s
    rescue URI::InvalidURIError
      nil
    end

    # Adds callbacks (already normalized) the shared application doesn't have yet.
    def allow_redirect_uris!(redirect_uris)
      application = find_or_create!

      application.with_lock do
        current = application.redirect_uri.split
        missing = (HOSTED_REDIRECT_URIS + redirect_uris).uniq - current
        next if missing.empty?
        raise TooManyRedirectUris, "Too many callbacks are registered" if current.size + missing.size > MAX_REDIRECT_URIS

        application.update!(redirect_uri: (current + missing).join("\n"))
      end

      application
    end

  end
end
