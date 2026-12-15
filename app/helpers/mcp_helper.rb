# frozen_string_literal: true

module McpHelper
  # What each scope lets an AI assistant do, in the user's words. Shown on the
  # consent screen and with each connected assistant.
  MCP_SCOPE_DESCRIPTIONS = {
    "users:read"         => "See your name and email",
    "organizations:read" => "See which organizations you're in",
    "ledgers:read"       => "See your organizations' transactions, including which are missing receipts",
    "receipts:read"      => "See receipts on your transactions and in your Receipt Bin",
    "receipts:create"    => "Upload receipts to your transactions and Receipt Bin",
  }.freeze

  MCP_CANNOT = [
    "Move money, send transfers, or issue or change cards",
    "Delete receipts or mark receipts as lost",
    "Edit transactions, memos, or tags",
    "Change your account or organization settings",
  ].freeze

  def mcp_agent(application)
    HcbMcp::KnownAgent.for(application)
  end

  # The assistant's logo in a rounded tile: a known agent's brand mark, or the
  # MCP logo for anything else.
  def mcp_agent_icon(application, size: 32, agent: mcp_agent(application), **options)
    tag.span(
      class: token_list("mcp-agent-icon", options.delete(:class)),
      style: "--mcp-agent-color: #{agent&.color || "#3c4858"}; width: #{size}px; height: #{size}px;",
      title: agent&.name,
      **options,
    ) do
      inline_icon(agent&.icon || "agents/mcp", size: (size * 0.62).round)
    end
  end

  # Where the client lives, as far as we can tell: its Client ID Metadata
  # Document's host (verified, since we fetched it from there), or the hosts it
  # redirects to.
  def mcp_client_location(application)
    if application.registration_type == "cimd"
      URI.parse(application.uid).host
    else
      hosts = HcbMcp::KnownAgent.application_hosts(application)
      hosts.all? { |host| HcbMcp::ClientRegistration::LOOPBACK_HOSTS.include?(host) } ? "an app on your computer" : hosts.to_sentence
    end
  rescue URI::InvalidURIError
    nil
  end

  def mcp_scope_descriptions(scopes)
    MCP_SCOPE_DESCRIPTIONS.filter_map { |scope, description| description if scopes.include?(scope) }
  end

  # The one line people paste into their assistant. The assistant fetches the
  # playbook (Mcp::SetupController) and connects itself, so the instructions
  # can change without anyone copying anything new.
  def mcp_setup_prompt
    "Set up HCB for me. Fetch #{HcbMcp.setup_url} and follow it."
  end

end
