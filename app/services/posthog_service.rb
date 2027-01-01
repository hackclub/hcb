# frozen_string_literal: true

module PosthogService
  DEFAULT_HOST = "https://us.i.posthog.com"

  DERIVED_HOSTS = {
    "https://us.i.posthog.com" => { assets: "https://us-assets.i.posthog.com", ui: "https://us.posthog.com" },
    "https://eu.i.posthog.com" => { assets: "https://eu-assets.i.posthog.com", ui: "https://eu.posthog.com" },
  }.freeze

  CLIENT_MUTEX = Mutex.new
  private_constant :CLIENT_MUTEX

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

  def self.tracking_enabled_for?(user)
    enabled? && user&.sessions_reported == true
  end

  def self.user_identity(user)
    return unless user

    {
      distinct_id: user.public_id,
      properties: {
        name: user.full_name,
        email: user.email,
        admin: user.admin?,
        auditor: user.auditor?,
      },
    }
  end

  # Process-local singleton PostHog::Client for server-side analytics (e.g. MCP
  # analytics). Keyed on Process.pid so forked Puma workers never inherit a dead
  # worker thread from the parent process.
  def self.client
    return unless enabled?

    config = [api_key, host]
    stale_client = nil

    active_client = CLIENT_MUTEX.synchronize do
      return @client if @client && @client_pid == Process.pid && @client_config == config

      stale_client = @client if @client && @client_pid == Process.pid

      require "posthog"

      unless @at_exit_registered
        at_exit { PosthogService.shutdown! }
        @at_exit_registered = true
      end

      @client_pid = Process.pid
      @client_config = config
      @client = PostHog::Client.new(
        api_key: config[0],
        host: config[1],
        test_mode: Rails.env.test?,
        on_error: proc { |status, msg| Rails.logger.warn("[PostHog] error #{status}: #{msg}") }
      )
    end

    stale_client&.shutdown(timeout: 5)
    active_client
  end

  def self.shutdown!
    client_to_shutdown = CLIENT_MUTEX.synchronize do
      next unless @client && @client_pid == Process.pid

      current = @client
      @client = nil
      @client_pid = nil
      @client_config = nil
      current
    end

    client_to_shutdown&.shutdown(timeout: 5)
  end
end
