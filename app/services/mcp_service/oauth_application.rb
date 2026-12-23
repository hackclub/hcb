# frozen_string_literal: true

module McpService
  # The one Doorkeeper application every MCP client signs in through.
  #
  # MCP clients expect to register themselves (RFC 7591) before signing in. So
  # that doesn't leave an application behind for every user, registration
  # (McpOauthController#register) hands out this shared, public application,
  # and it takes any well-formed callback (see the Doorkeeper initializer).
  #
  # That's as open as dynamic client registration always is: anyone can start a
  # sign-in that sends the code to their own callback. The consent screen is the
  # defense, so it shows where the user is being sent. PKCE binds each code to
  # the client instance that asked for it.
  module OauthApplication
    UID = "hcb-mcp"
    NAME = "HCB MCP"

    # Hosts to refuse callbacks to, to shut out a client that's being abused.
    BLOCKED_REDIRECT_HOSTS = %w[].freeze

    LOOPBACK_HOSTS = %w[localhost 127.0.0.1 [::1]].freeze

    # Schemes a browser can run or read locally, which are never callbacks.
    FORBIDDEN_SCHEMES = %w[javascript data file vbscript about blob view-source].freeze

    module_function

    def find_or_create!
      Doorkeeper::Application.create_with(
        name: NAME,
        # Doorkeeper requires one; allowed_redirect_uri? decides which callbacks work.
        redirect_uri: "http://localhost/",
        scopes: McpController::SCOPE,
        confidential: false,
        owner: User.system_user
      ).find_or_create_by!(uid: UID)
    rescue ActiveRecord::RecordNotUnique
      retry
    end

    # https anywhere, http only on loopback (apps on the user's own computer),
    # or an app's own scheme (cursor://, vscode://).
    def allowed_redirect_uri?(value)
      uri = URI.parse(value.to_s)
      return false if uri.scheme.blank? || uri.fragment || uri.userinfo
      return false if uri.host.present? && BLOCKED_REDIRECT_HOSTS.include?(uri.host.downcase)

      case uri.scheme.downcase
      when "https" then uri.host.present?
      when "http" then loopback?(uri)
      else FORBIDDEN_SCHEMES.exclude?(uri.scheme.downcase)
      end
    rescue URI::InvalidURIError
      false
    end

    # Whether `resource` (RFC 8707), the server an MCP client asked for a token
    # for, is HCB's MCP server: the same address the protected resource
    # metadata gives, on the host this request came in on. Clients from before
    # the spec required it may leave it out, which is fine, since these tokens
    # only work on /mcp anyway.
    def resource_allowed?(resource, path: "/mcp")
      return true if resource.blank?

      expected = normalize_resource("#{Current.request_base_url}#{path}")
      Array(resource).all? { |value| value.is_a?(String) && normalize_resource(value) == expected }
    end

    def normalize_resource(value)
      uri = URI.parse(value)
      return unless uri.is_a?(URI::HTTP) && uri.host.present? && uri.query.nil? && uri.fragment.nil? && uri.userinfo.nil?

      port = ":#{uri.port}" unless uri.port == uri.default_port
      "#{uri.scheme.downcase}://#{uri.host.downcase}#{port}#{uri.path.chomp("/")}"
    rescue URI::InvalidURIError
      nil
    end

    def loopback?(uri)
      uri.scheme == "http" && LOOPBACK_HOSTS.include?(uri.host)
    end

  end
end
