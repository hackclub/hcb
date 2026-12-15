# frozen_string_literal: true

module HcbMcp
  # Client ID Metadata Documents (the MCP 2026-07-28 default way for clients
  # to identify themselves): the client_id is an https URL serving the client's
  # metadata as JSON, so no registration step is needed. We fetch it the first
  # time we see the client (and again once it's stale), and keep a Doorkeeper
  # application for it keyed by that URL.
  #
  # https://datatracker.ietf.org/doc/draft-ietf-oauth-client-id-metadata-document/
  module ClientMetadataDocument
    class Error < StandardError; end

    REFRESH_AFTER = 12.hours
    MAX_BYTES = 16.kilobytes
    TIMEOUT = 5 # seconds

    def self.client_id?(client_id)
      client_id.to_s.start_with?("https://")
    end

    # The Doorkeeper application for a metadata document URL, fetched (or
    # refreshed) as needed. Raises Error when it can't be used.
    def self.resolve!(client_id)
      validate_client_id!(client_id)

      application = Doorkeeper::Application.find_by(uid: client_id)
      if application.present?
        raise Error, "This client_id is not an MCP client" unless application.mcp_client?
        return application if application.metadata_fetched_at&.after?(REFRESH_AFTER.ago)
      end

      begin
        metadata = fetch(client_id)
      rescue Error => e
        # A known client keeps working through a blip in its metadata host.
        raise e if application.nil?

        Rails.error.report(e, handled: true, context: { client_id: })
        return application
      end

      raise Error, "The client metadata document's client_id doesn't match its URL" unless metadata["client_id"] == client_id

      attributes = ClientRegistration.application_attributes(metadata, registration_type: "cimd")
      attributes[:client_uri] ||= "https://#{URI.parse(client_id).host}"
      attributes[:metadata_fetched_at] = Time.current

      application ||= Doorkeeper::Application.new(uid: client_id)
      application.update!(attributes)
      application
    rescue ClientRegistration::Error => e
      raise Error, e.message
    rescue ActiveRecord::RecordNotUnique
      # Another request registered it first.
      Doorkeeper::Application.find_by!(uid: client_id)
    end

    def self.validate_client_id!(client_id)
      uri = URI.parse(client_id)

      raise Error, "client_id must be an https URL" unless uri.is_a?(URI::HTTPS) && uri.host.present?
      raise Error, "client_id must have a path" if uri.path.blank? || uri.path == "/"
      raise Error, "client_id must not have a fragment" if uri.fragment.present?
      raise Error, "client_id must not include credentials" if uri.userinfo.present?
      raise Error, "client_id must not contain dot segments" if uri.path.split("/").intersect?([".", ".."])
      raise Error, "client_id is too long" if client_id.length > ClientRegistration::MAX_URI_LENGTH
    rescue URI::InvalidURIError
      raise Error, "client_id is not a valid URL"
    end

    # Fetched through SsrfFilter: https only, no redirects, and every resolved
    # address checked against private, loopback and link-local ranges.
    def self.fetch(url)
      body = +""
      response = SsrfFilter.get(
        url,
        scheme_whitelist: %w[https],
        max_redirects: 0,
        headers: { "Accept" => "application/json", "User-Agent" => "HCB MCP (+#{HcbMcp.base_url})" },
        http_options: { open_timeout: TIMEOUT, read_timeout: TIMEOUT, write_timeout: TIMEOUT },
      ) do |res|
        res.read_body do |chunk|
          body << chunk
          raise Error, "The client metadata document is too large" if body.bytesize > MAX_BYTES
        end
      end

      raise Error, "The client metadata document couldn't be fetched (HTTP #{response.code})" unless response.is_a?(Net::HTTPSuccess)

      JSON.parse(body)
    rescue JSON::ParserError
      raise Error, "The client metadata document isn't valid JSON"
    rescue SsrfFilter::Error, SocketError, SystemCallError, Timeout::Error, OpenSSL::SSL::SSLError, IOError => e
      raise Error, "The client metadata document couldn't be fetched (#{e.class.name.demodulize})"
    end

  end
end
