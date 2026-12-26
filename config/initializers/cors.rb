# frozen_string_literal: true

# Be sure to restart your server when you modify this file.

# Avoid CORS issues when API is called from the frontend app.
# Handle Cross-Origin Resource Sharing (CORS) in order to accept cross-origin Ajax requests.

# Read more: https://github.com/cyu/rack-cors

Rails.application.config.middleware.insert_before 0, Rack::Cors do
  # MCP clients can run in a browser (the MCP Inspector, web-based agents), so
  # the MCP server and the OAuth endpoints it points them to take any origin.
  # None of them use cookies: /mcp needs a bearer token, which browsers never
  # attach on their own. WWW-Authenticate must be readable, since it's how a
  # client finds where to sign in (see McpController#authenticate!).
  allow do
    origins "*"

    resource "/mcp",
             headers: :any,
             methods: %i[get post delete options],
             expose: ["WWW-Authenticate", "Mcp-Session-Id", "MCP-Protocol-Version"]
    resource "/admin/mcp",
             headers: :any,
             methods: %i[get post delete options],
             expose: ["WWW-Authenticate", "Mcp-Session-Id", "MCP-Protocol-Version"]
    resource "/admin/mcp/oauth/register", headers: :any, methods: %i[post options]
    resource "/.well-known/oauth-protected-resource/admin/mcp", headers: :any, methods: %i[get options]
    resource "/.well-known/oauth-authorization-server/admin/mcp", headers: :any, methods: %i[get options]
    resource "/mcp/oauth/register", headers: :any, methods: %i[post options]
    resource "/.well-known/oauth-protected-resource", headers: :any, methods: %i[get options]
    resource "/.well-known/oauth-protected-resource/mcp", headers: :any, methods: %i[get options]
    resource "/.well-known/oauth-authorization-server", headers: :any, methods: %i[get options]
    resource "/api/v4/oauth/token", headers: :any, methods: %i[post options]
    resource "/api/v4/oauth/revoke", headers: :any, methods: %i[post options]
  end

  domains = %w{https://hackclub.com localhost}.freeze

  allow do
    origins "https://hackclub.com", "https://bank.engineering", "https://hcb-engr.hackclub.dev"

    resource "/api/current_user",
             credentials: true
  end

  allow do
    origins do |source, _env|
      domains.each do |domain|
        parsed = URI.parse(source)
        domain == source || domain == parsed.host
      end
    end

    resource "/api/*",
             headers: :any,
             methods: %i[get post put patch delete options head],
             expose: ["X-Next-Page", "X-Offset", "X-Page", "X-Per-Page", "X-Prev-Page", "X-Request-Id", "X-Runtime", "X-Total", "X-Total-Pages"]

    resource "*",
             headers: :any,
             methods: %i[get post put patch delete options head]
  end
end
