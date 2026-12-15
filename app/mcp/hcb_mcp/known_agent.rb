# frozen_string_literal: true

module HcbMcp
  # AI assistants we recognize, so connected agents get a familiar name and
  # logo instead of whatever they registered as. Anything else falls back to
  # the generic MCP logo and its self-reported name.
  #
  # Matched on the hosts the client is tied to (its Client ID Metadata Document
  # URL, client_uri and redirect URIs), then on its registered name. A name
  # alone is self-asserted, so it only picks the icon; the consent screen still
  # shows the client's hosts so users can tell an imitation apart.
  KnownAgent = Data.define(:key, :name, :hosts, :name_pattern, :color) do
    def icon
      "agents/#{key}"
    end

    def matches_host?(host)
      host = host.to_s.downcase.delete_suffix(".")
      hosts.any? { |known| host == known || host.end_with?(".#{known}") }
    end

    def self.all
      KnownAgent::AGENTS
    end

    def self.find(key)
      KnownAgent::AGENTS.find { |agent| agent.key == key.to_s }
    end

    def self.for(application)
      return nil if application.nil?

      hosts = application_hosts(application)
      KnownAgent::AGENTS.find { |agent| hosts.any? { |host| agent.matches_host?(host) } } ||
        KnownAgent::AGENTS.find { |agent| agent.name_pattern.match?(application.name.to_s) }
    end

    def self.application_hosts(application)
      urls = [application.uid, application.try(:client_uri), *application.redirect_uri.to_s.split]
      urls.filter_map do |url|
        uri = URI.parse(url.to_s)
        uri.host if uri.is_a?(URI::HTTP)
      rescue URI::InvalidURIError
        nil
      end.uniq
    end
  end

  KnownAgent::AGENTS = [
    KnownAgent.new(key: "claude", name: "Claude", hosts: %w[claude.ai claude.com anthropic.com], name_pattern: /\bclaude\b/i, color: "#D97757"),
    KnownAgent.new(key: "chatgpt", name: "ChatGPT", hosts: %w[chatgpt.com openai.com], name_pattern: /\b(chat\s?gpt|openai)\b/i, color: "#0D0D0D"),
    # Grok Bot, not xAI's Grok assistant (a separate product); no hosts we can verify yet.
    KnownAgent.new(key: "grokbot", name: "Grok Bot", hosts: [], name_pattern: /\bgrok[\s_-]*bot\b/i, color: "#0A0A0A"),
    KnownAgent.new(key: "muse", name: "Muse", hosts: %w[meta.ai], name_pattern: /\bmuse\b/i, color: "#0064E0"),
  ].freeze
end
