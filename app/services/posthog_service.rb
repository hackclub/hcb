# frozen_string_literal: true

module PosthogService
  DEFAULT_HOST = "https://us.i.posthog.com"

  DERIVED_HOSTS = {
    "https://us.i.posthog.com" => { assets: "https://us-assets.i.posthog.com", ui: "https://us.posthog.com" },
    "https://eu.i.posthog.com" => { assets: "https://eu-assets.i.posthog.com", ui: "https://eu.posthog.com" },
  }.freeze

  def self.api_key
    Credentials.fetch(:POSTHOG, :KEY).presence
  end

  def self.host
    Credentials.fetch(:POSTHOG, :HOST, fallback: DEFAULT_HOST).to_s.chomp("/")
  end

  def self.assets_host
    Credentials.fetch(:POSTHOG, :ASSETS_HOST).presence&.chomp("/") || DERIVED_HOSTS.dig(host, :assets) || host
  end

  def self.ui_host
    Credentials.fetch(:POSTHOG, :UI_HOST).presence&.chomp("/") || DERIVED_HOSTS.dig(host, :ui) || host
  end

  def self.proxy_path
    Rails.configuration.constants[:posthog_proxy_path]
  end

  def self.proxy_path?(path)
    normalized = ActionDispatch::Journey::Router::Utils.normalize_path(path.to_s)
    normalized == proxy_path || normalized.start_with?("#{proxy_path}/")
  end

  def self.enabled?
    (Rails.env.production? || ENV["POSTHOG_ENABLED"] == "true") && api_key.present?
  end
end
