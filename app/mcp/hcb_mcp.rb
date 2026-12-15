# frozen_string_literal: true

# The HCB MCP server: lets AI assistants (Claude, ChatGPT, …) read a user's
# transactions and upload receipts on their behalf, over the Model Context
# Protocol (https://modelcontextprotocol.io, spec 2026-07-28 with 2025-11-25
# clients still supported by the `mcp` gem).
#
# HCB is both the OAuth 2.1 authorization server (Doorkeeper) and the MCP
# resource server (McpController). Tokens issued to MCP clients are bound to
# this resource: they only work at /mcp, and /api/v4 rejects them.
module HcbMcp
  FLAG = :hcb_mcp

  # Every scope an MCP token can carry. `restricted` turns on per-action scope
  # enforcement should a token ever reach the v4 API; MCP tokens can't, but it
  # keeps them least-privilege by construction. `receipts:create` is upload-only:
  # MCP clients never get `receipts:write`, which also deletes receipts and marks
  # transactions no/lost.
  SCOPES = %w[
    restricted
    users:read
    organizations:read
    ledgers:read
    receipts:read
    receipts:create
  ].freeze

  SERVER_NAME = "hcb"
  SERVER_TITLE = "HCB"

  def self.enabled_for?(user)
    user.present? && Flipper.enabled?(FLAG, user)
  end

  # Whether anyone at all has access: the unauthenticated discovery and
  # registration endpoints only answer once the flag is on for someone.
  def self.launched?
    Flipper.feature(FLAG).state != :off
  end

  def self.base_url
    options = Rails.application.routes.default_url_options
    protocol = options[:protocol] || (Rails.env.local? ? "http" : "https")
    "#{protocol.delete_suffix("://")}://#{options.fetch(:host)}"
  end

  def self.host
    URI.parse(base_url).host
  end

  # The canonical RFC 8707 resource identifier, and the URL users paste into
  # their AI assistant.
  def self.resource_url
    "#{base_url}/mcp"
  end

  # The playbook AI assistants fetch and follow to connect themselves
  # (app/views/mcp/setup/show.md.erb).
  def self.setup_url
    "#{base_url}/mcp/setup.md"
  end

  def self.issuer
    base_url
  end

  def self.protected_resource_metadata
    MCP::Server::OAuth::ProtectedResourceMetadata.new(
      resource: resource_url,
      authorization_servers: [issuer],
      scopes_supported: SCOPES,
      resource_name: "HCB",
      resource_documentation: "#{base_url}/my/settings/integrations",
    )
  end

  def self.mcp_token?(api_token)
    api_token&.application&.mcp_client? || false
  end

  # The scopes an MCP client gets for a requested scope string: what it asked
  # for, capped to SCOPES, always with `restricted`; everything when it asked
  # for nothing we know.
  def self.grantable_scopes(requested)
    requested = requested.to_s.split & SCOPES
    requested = SCOPES if (requested - ["restricted"]).empty?

    (["restricted"] + requested).uniq
  end

end
