# frozen_string_literal: true

# First-party reverse proxy for PostHog analytics, feature flags, static
# extension bundles (e.g. session recorder), and session replay ingestion.
#
# Never forwards HCB cookies, Authorization headers, or CSRF tokens upstream,
# and strictly allowlists PostHog endpoint paths and safe response Content-Types.
class PosthogProxyController < ActionController::API
  MAX_BODY_BYTES = Rails.configuration.constants[:posthog_proxy_max_bytes]

  SAFE_PATH_PATTERN = /\A\/[a-zA-Z0-9._\/-]+\z/

  INGESTION_PATH_PREFIXES = %w[
    /e
    /s
    /i/v0/e
    /flags
    /decide
    /batch
    /capture
    /engage
    /track
    /api/web_experiments
    /api/early_access_features
  ].freeze

  SAFE_RESPONSE_CONTENT_TYPES = %w[
    application/json
    application/javascript
    text/javascript
    text/plain
    text/css
    application/octet-stream
  ].freeze

  PASSTHROUGH_RESPONSE_HEADERS = {
    "cache-control" => "Cache-Control",
    "etag"          => "ETag",
    "last-modified" => "Last-Modified",
    "vary"          => "Vary",
  }.freeze

  def proxy
    return head :not_found unless PosthogService.enabled?

    subpath = extract_subpath
    upstream_host = resolve_upstream_host(subpath)
    return head :not_found unless upstream_host

    return head :content_too_large if request.content_length.to_i > MAX_BODY_BYTES

    body = read_bounded_body
    return head :content_too_large if body == :too_large

    upstream_response = forward_request(upstream_host, subpath, body)
    write_proxy_response(upstream_response)
  rescue Faraday::Error => e
    Rails.logger.warn("[posthog-proxy] upstream error: #{e.class}: #{e.message}")
    head :bad_gateway
  end

  private

  def extract_subpath
    prefix = PosthogService.proxy_path
    path = request.original_fullpath.to_s.split("?", 2).first.to_s
    return nil unless path.start_with?("#{prefix}/")

    subpath = path.delete_prefix(prefix)
    return nil unless subpath.match?(SAFE_PATH_PATTERN)
    return nil if subpath.include?("..") || subpath.include?("//")

    subpath
  end

  def resolve_upstream_host(subpath)
    return nil if subpath.blank?

    if asset_path?(subpath)
      return nil unless request.get? || request.head?

      PosthogService.assets_host
    elsif ingestion_path?(subpath)
      PosthogService.host
    end
  end

  def asset_path?(subpath)
    return true if subpath.start_with?("/static/")

    if subpath.start_with?("/array/")
      token = subpath.split("/")[2]
      return token.present? &&
             ActiveSupport::SecurityUtils.secure_compare(token, PosthogService.api_key) &&
             /\A\/array\/[^\/]+\/config(?:\.js)?\z/.match?(subpath)
    end

    false
  end

  def ingestion_path?(subpath)
    INGESTION_PATH_PREFIXES.any? do |prefix|
      subpath == prefix || subpath == "#{prefix}/"
    end
  end

  def read_bounded_body
    return nil unless request.post?

    request.body.rewind if request.body.respond_to?(:rewind)
    raw = request.body.read(MAX_BODY_BYTES + 1)
    return nil if raw.nil? || raw.empty?
    return :too_large if raw.bytesize > MAX_BODY_BYTES

    raw
  end

  def forward_request(upstream_host, subpath, body)
    target_path = request.query_string.present? ? "#{subpath}?#{request.query_string}" : subpath

    connection = Faraday.new(url: upstream_host) do |f|
      f.options.open_timeout = 3
      f.options.timeout = 10
    end

    connection.run_request(
      request.method.downcase.to_sym,
      target_path,
      body,
      forwarded_headers
    )
  end

  def forwarded_headers
    headers = {}
    headers["Content-Type"] = request.headers["Content-Type"] if request.headers["Content-Type"].present?
    headers["Content-Encoding"] = request.headers["Content-Encoding"] if request.headers["Content-Encoding"].present?
    headers["Accept"] = request.headers["Accept"] if request.headers["Accept"].present?
    headers["User-Agent"] = request.user_agent if request.user_agent.present?
    headers["X-Forwarded-For"] = request.remote_ip if request.remote_ip.present?
    headers
  end

  def write_proxy_response(upstream_response)
    PASSTHROUGH_RESPONSE_HEADERS.each do |upstream_key, response_key|
      value = upstream_response.headers[upstream_key]
      response.headers[response_key] = value if value.present?
    end

    if request.head? || upstream_response.body.blank?
      head upstream_response.status
    else
      render body: upstream_response.body,
             status: upstream_response.status,
             content_type: safe_content_type(upstream_response.headers["content-type"])
    end
  end

  def safe_content_type(raw_content_type)
    mime = raw_content_type.to_s.split(";").first.to_s.strip.downcase
    return raw_content_type if SAFE_RESPONSE_CONTENT_TYPES.include?(mime)

    "application/octet-stream"
  end

end
