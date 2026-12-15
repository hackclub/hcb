# frozen_string_literal: true

module HcbMcp
  # Powers the live setup checklist on Settings → Integrations: as the user's
  # AI assistant opens the consent screen, gets a token, connects and calls its
  # first tool, the checklist ticks itself off.
  #
  # Milestones are ephemeral, so they live in the cache rather than the
  # database. Authorization is read from the access grants themselves.
  module Onboarding
    EXPIRY = 2.hours

    EVENTS = %w[authorize_started connected tool_called].freeze

    def self.track(user, event, application: nil)
      raise ArgumentError, "unknown onboarding event #{event}" unless EVENTS.include?(event.to_s)
      return if user.nil?

      data = Rails.cache.read(cache_key(user)) || {}
      data[event.to_s] = { "at" => Time.current.iso8601(6), "application_id" => application&.id }
      Rails.cache.write(cache_key(user), data, expires_in: EXPIRY)
    rescue => e
      # Never fail an MCP request or an authorization over the checklist.
      Rails.error.report(e, handled: true)
    end

    # The checklist for setup started at `since`. Later steps only count when
    # they come from the client the user just authorized, so an assistant that
    # was already connected can't tick off a new setup.
    def self.status(user, since:)
      data = Rails.cache.read(cache_key(user)) || {}
      happened = ->(event) do
        at = data.dig(event, "at")&.then { |t| Time.zone.parse(t) }
        at.present? && at >= since ? data[event] : nil
      end

      grant = Doorkeeper::AccessGrant
              .where(resource_owner_id: user.id, application_id: Doorkeeper::Application.mcp_clients.select(:id))
              .where(created_at: since..)
              .order(created_at: :desc)
              .first
      application = grant&.application

      from_application = ->(event) { (entry = happened.call(event)).present? && application.present? && entry["application_id"] == application.id }

      {
        started: happened.call("authorize_started").present? || application.present?,
        authorized: application.present?,
        connected: from_application.call("connected") || from_application.call("tool_called"),
        tool_called: from_application.call("tool_called"),
        application:,
        # Who's asking, so the checklist can name them while the user approves
        agent: application || Doorkeeper::Application.mcp_clients.find_by(id: happened.call("authorize_started")&.dig("application_id")),
      }
    end

    def self.cache_key(user)
      "hcb_mcp/onboarding/#{user.id}"
    end

  end
end
