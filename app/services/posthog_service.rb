# frozen_string_literal: true

module PosthogService
  DEFAULT_HOST = "https://us.i.posthog.com"

  def self.api_key
    Credentials.fetch(:POSTHOG, :KEY).presence
  end

  def self.host
    Credentials.fetch(:POSTHOG, :HOST, fallback: DEFAULT_HOST).to_s.chomp("/")
  end

  def self.assets_host
    explicit = Credentials.fetch(:POSTHOG, :ASSETS_HOST).presence
    return explicit.chomp("/") if explicit

    case host
    when "https://us.i.posthog.com" then "https://us-assets.i.posthog.com"
    when "https://eu.i.posthog.com" then "https://eu-assets.i.posthog.com"
    else host
    end
  end

  def self.ui_host
    explicit = Credentials.fetch(:POSTHOG, :UI_HOST).presence
    return explicit.chomp("/") if explicit

    case host
    when "https://us.i.posthog.com" then "https://us.posthog.com"
    when "https://eu.i.posthog.com" then "https://eu.posthog.com"
    else host
    end
  end

  def self.proxy_path
    Rails.configuration.constants[:posthog_proxy_path]
  end

  def self.enabled?
    (Rails.env.production? || ENV["POSTHOG_ENABLED"] == "true") && api_key.present?
  end
end
