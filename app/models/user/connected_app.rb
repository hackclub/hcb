# frozen_string_literal: true

class User
  # An app connected to someone's account, for its card on Security → Sessions.
  #
  # There's one per OAuth application, except for AI apps: they all sign in
  # through HCB's one shared MCP application, so they get one per client (see
  # McpService::Client) instead of all sharing a card, and a single "Sign out".
  #
  # The card shows where the person was when they approved the app, from the
  # browser session they approved it in. The IP a token was issued to is where
  # the app's servers are, which means nothing to the person, so it's only
  # shown for apps that run on their own computer.
  class ConnectedApp
    attr_reader :application, :client, :tokens

    def self.for(user)
      user.api_tokens
          .where.not(application_id: nil)
          .accessible
          .includes(:application, access_grant: :user_session)
          .group_by { |token| [token.application, client_for(token)] }
          .map { |(application, client), tokens| new(application:, client:, tokens:) }
    end

    # Signs the app out everywhere, refresh tokens included, which outlive the
    # access tokens .for lists.
    def self.revoke!(user, application_id:, client_key: nil)
      tokens = user.api_tokens.where(application_id:).not_revoked.includes(:application, :access_grant)
      tokens = tokens.select { |token| client_for(token)&.key == client_key } if client_key.present?
      tokens.each(&:revoke)
    end

    def self.client_for(token)
      return nil unless token.application&.uid == McpService::OauthApplication::UID

      McpService::Client.for_redirect_uri(token.access_grant&.redirect_uri)
    end

    def initialize(application:, client:, tokens:)
      @application = application
      @client = client
      @tokens = tokens.sort_by(&:created_at).reverse
    end

    def ai?
      application.uid == McpService::OauthApplication::UID
    end

    def name
      client&.name || (ai? ? "AI app" : application.name)
    end

    def client_key
      client&.key
    end

    def latest_token
      tokens.first
    end

    # The approval the card's details come from. Each approval issues its own
    # grant, and every token refreshed from it keeps pointing back to it.
    def latest_grant
      latest_token.access_grant
    end

    def approved_from
      latest_grant&.user_session
    end

    def authorized_at
      latest_grant&.created_at || latest_token.created_at
    end

    # What the sessions list is sorted by, alongside browser sessions.
    delegate :created_at, to: :latest_token

    def authorization_count
      tokens.map { |token| token.access_grant_id ? [:grant, token.access_grant_id] : [:token, token.id] }.uniq.size
    end

    def last_used_at
      tokens.filter_map(&:last_used_at).max
    end

    # Whether the app runs on the person's own computer, so the IP it signs in
    # from is theirs too. When we can't tell, assume it doesn't.
    def local?
      return client.local? if client
      return false if ai?

      redirect_uris = latest_grant ? [latest_grant.redirect_uri] : application.redirect_uri.to_s.split
      redirect_uris.all? { |uri| local_redirect_uri?(uri) }
    end

    # Where to put the app on the map: where the person approved it, or for an
    # app on their own computer, where it signed in from. Nil when neither is
    # known, so the card shows no map rather than a misleading one.
    def coordinates
      if approved_from&.latitude.present? && approved_from.longitude.present?
        [approved_from.latitude, approved_from.longitude]
      elsif local? && approved_from.nil? && latest_token.latitude.present? && latest_token.longitude.present?
        [latest_token.latitude, latest_token.longitude]
      end
    end

    def ip
      approved_from ? approved_from.ip : (latest_token.ip_address&.to_s if local?)
    end

    # The browser and system the person approved it from, like "Chrome 131 on macOS 15".
    def device_info
      [approved_from&.device_info, approved_from&.os_info].compact_blank.join(" on ").presence
    end

    private

    def local_redirect_uri?(value)
      uri = URI.parse(value.to_s)
      return true if uri.scheme.blank? || uri.to_s.start_with?("urn:ietf:wg:oauth:2.0:oob")

      uri.scheme == "http" ? McpService::OauthApplication.loopback?(uri) : uri.scheme != "https"
    rescue URI::InvalidURIError
      false
    end

  end

end
