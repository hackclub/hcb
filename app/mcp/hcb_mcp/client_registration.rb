# frozen_string_literal: true

module HcbMcp
  # Turns MCP client metadata (from a Client ID Metadata Document or a Dynamic
  # Client Registration request) into a Doorkeeper application. Every MCP
  # client is a third-party, untrusted application whose scopes are capped to
  # HcbMcp::SCOPES, whatever it asks for.
  module ClientRegistration
    class Error < StandardError; end

    MAX_REDIRECT_URIS = 10
    MAX_NAME_LENGTH = 100
    MAX_URI_LENGTH = 2_000

    SUPPORTED_AUTH_METHODS = %w[none client_secret_post client_secret_basic].freeze
    SUPPORTED_GRANT_TYPES = %w[authorization_code refresh_token].freeze
    SUPPORTED_RESPONSE_TYPES = %w[code].freeze

    # Schemes that could run code or read local files if a browser followed them.
    FORBIDDEN_SCHEMES = %w[javascript data file vbscript about blob].freeze
    LOOPBACK_HOSTS = %w[localhost 127.0.0.1 [::1] ::1].freeze

    # Validates the client metadata that matters to us (RFC 7591 §2) and
    # returns the attributes of the Doorkeeper application to save.
    def self.application_attributes(metadata, registration_type:)
      raise Error, "Client metadata must be a JSON object" unless metadata.is_a?(Hash)

      redirect_uris = Array.wrap(metadata["redirect_uris"])
      raise Error, "redirect_uris must list at least one redirect URI" if redirect_uris.empty?
      raise Error, "redirect_uris may list at most #{MAX_REDIRECT_URIS} redirect URIs" if redirect_uris.size > MAX_REDIRECT_URIS

      redirect_uris.each { |uri| validate_redirect_uri!(uri) }

      auth_method = metadata["token_endpoint_auth_method"].presence || "none"
      raise Error, "token_endpoint_auth_method must be one of #{SUPPORTED_AUTH_METHODS.join(", ")}" unless SUPPORTED_AUTH_METHODS.include?(auth_method)

      grant_types = Array.wrap(metadata["grant_types"].presence || ["authorization_code"])
      raise Error, "grant_types may only include #{SUPPORTED_GRANT_TYPES.join(", ")}" unless (grant_types - SUPPORTED_GRANT_TYPES).empty?

      response_types = Array.wrap(metadata["response_types"].presence || ["code"])
      raise Error, "response_types may only include code" unless (response_types - SUPPORTED_RESPONSE_TYPES).empty?

      {
        name: client_name(metadata),
        redirect_uri: redirect_uris.join("\n"),
        client_uri: http_url(metadata["client_uri"]),
        confidential: auth_method != "none",
        scopes: HcbMcp::SCOPES.join(" "),
        trusted: false,
        mcp_client: true,
        registration_type:,
      }
    end

    def self.client_name(metadata)
      name = metadata["client_name"].to_s.squish.gsub(/[[:cntrl:]]/, "")
      name = "MCP client" if name.blank?

      name.truncate(MAX_NAME_LENGTH)
    end

    # Redirect URIs per OAuth 2.1 and RFC 8252: https anywhere, plain http only
    # on loopback (native apps such as Claude Code listen on localhost), or a
    # private-use scheme such as cursor:// for desktop apps.
    def self.validate_redirect_uri!(redirect_uri)
      raise Error, "Each redirect URI must be a string" unless redirect_uri.is_a?(String)
      raise Error, "Redirect URIs must be at most #{MAX_URI_LENGTH} characters" if redirect_uri.length > MAX_URI_LENGTH

      uri = URI.parse(redirect_uri)
      scheme = uri.scheme&.downcase

      raise Error, "Redirect URI #{redirect_uri} must be absolute" if scheme.blank?
      raise Error, "Redirect URI #{redirect_uri} must not have a fragment" if uri.fragment.present?
      raise Error, "Redirect URI #{redirect_uri} uses a forbidden scheme" if FORBIDDEN_SCHEMES.include?(scheme)

      case scheme
      when "https"
        raise Error, "Redirect URI #{redirect_uri} must have a host" if uri.host.blank?
      when "http"
        raise Error, "Redirect URI #{redirect_uri} must use https unless it is on localhost" unless LOOPBACK_HOSTS.include?(uri.host&.downcase)
      else
        raise Error, "Redirect URI #{redirect_uri} has an invalid scheme" unless scheme.match?(/\A[a-z][a-z0-9+.-]*\z/)
      end
    rescue URI::InvalidURIError
      raise Error, "Redirect URI #{redirect_uri} is not a valid URI"
    end

    def self.http_url(value)
      return nil unless value.is_a?(String) && value.length <= MAX_URI_LENGTH

      uri = URI.parse(value)
      uri.is_a?(URI::HTTPS) && uri.host.present? ? value : nil
    rescue URI::InvalidURIError
      nil
    end

  end
end
