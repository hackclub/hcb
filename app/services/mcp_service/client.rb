# frozen_string_literal: true

module McpService
  # Which AI app an MCP sign-in came from. Every MCP client signs in through
  # one shared application (see OauthApplication), so the only thing that sets
  # them apart is where HCB sends the user back after they approve: the grant's
  # redirect URI. For web apps that's reliable, since a client can't use
  # another's address without sending the code there instead of to itself.
  Client = Data.define(:key, :name, :icon, :color, :local) do
    alias_method :local?, :local

    def self.for_redirect_uri(redirect_uri)
      uri = URI.parse(redirect_uri.to_s)
      scheme = uri.scheme.to_s.downcase
      host = uri.host.to_s.downcase.delete_suffix(".")

      if scheme == "https" && host.present?
        Client::KNOWN.find { |known| known.host?(host) }&.client ||
          new(key: "https://#{host}", name: host, icon: Client::GENERIC_ICON, color: nil, local: false)
      elsif OauthApplication.loopback?(uri)
        new(key: "local", name: "An app on your computer", icon: Client::GENERIC_ICON, color: nil, local: true)
      elsif scheme.present?
        Client::KNOWN.find { |known| known.schemes.include?(scheme) }&.client ||
          new(key: "#{scheme}://", name: "An app on your computer", icon: Client::GENERIC_ICON, color: nil, local: true)
      else
        Client::UNKNOWN
      end
    rescue URI::InvalidURIError
      Client::UNKNOWN
    end

    def unknown? = self == Client::UNKNOWN
  end

  Client::GENERIC_ICON = "agents/mcp"

  # Connected before tokens remembered their grant, so there's no telling which app it is.
  Client::UNKNOWN = Client.new(key: "unknown", name: "AI app", icon: Client::GENERIC_ICON, color: nil, local: false)

  Client::Known = Data.define(:client, :hosts, :schemes) do
    def host?(host)
      hosts.any? { |known| host == known || host.end_with?(".#{known}") }
    end
  end

  Client::KNOWN = [
    Client::Known.new(client: Client.new(key: "claude", name: "Claude", icon: "agents/claude", color: "#D97757", local: false),
                      hosts: %w[claude.ai claude.com anthropic.com], schemes: []),
    Client::Known.new(client: Client.new(key: "chatgpt", name: "ChatGPT", icon: "agents/chatgpt", color: "#0D0D0D", local: false),
                      hosts: %w[chatgpt.com openai.com], schemes: []),
    # Editors on the user's computer. vscode.dev only hands the code back to the local app.
    Client::Known.new(client: Client.new(key: "cursor", name: "Cursor", icon: Client::GENERIC_ICON, color: nil, local: true),
                      hosts: [], schemes: %w[cursor]),
    Client::Known.new(client: Client.new(key: "vscode", name: "VS Code", icon: Client::GENERIC_ICON, color: nil, local: true),
                      hosts: %w[vscode.dev], schemes: %w[vscode vscode-insiders]),
  ].freeze
end
