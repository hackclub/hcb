# frozen_string_literal: true

module AdminMcp
  # Each agent gets its own Doorkeeper application, unlike /mcp, where every
  # client shares one. That's how HCB can say which agent did what (A13), and
  # limit or disconnect one without touching the others (R6, A14).
  module OauthApplication
    UID_PREFIX = "hcb-admin-mcp-"
    PATH = "/admin/mcp"

    module_function

    def ours?(application) = application&.uid.to_s.start_with?(UID_PREFIX)

    def create!(name:, redirect_uris: ["http://localhost/"])
      Doorkeeper::Application.create!(
        uid: "#{UID_PREFIX}#{SecureRandom.hex(12)}",
        name: name.to_s.squish.truncate(60).presence || "Unnamed agent",
        redirect_uri: redirect_uris.join("\n"),
        scopes: AdminMcp::SCOPE,
        confidential: false,
        owner: User.system_user
      )
    end

    # One of the callbacks the client registered. Apps on someone's computer pick
    # a new port each time, so the port doesn't count there (RFC 8252).
    def redirect_uri_allowed?(application, value)
      return false unless McpService::OauthApplication.allowed_redirect_uri?(value)

      application.redirect_uri.split.any? { |registered| registered == value || same_but_port?(registered, value) }
    end

    def same_but_port?(registered, value)
      a, b = [registered, value].map { |uri| URI.parse(uri) }
      McpService::OauthApplication.loopback?(a) && McpService::OauthApplication.loopback?(b) && [a.host, a.path, a.query] == [b.host, b.path, b.query]
    end

    def resource_allowed?(resource) = McpService::OauthApplication.resource_allowed?(resource, path: PATH)

    # A token to paste into an agent nobody is there to sign in for (W1).
    def create_token!(user:, name:)
      ApiToken.create!(application: create!(name:), user:, scopes: AdminMcp::SCOPE, expires_in: nil)
    end

  end
end
