# frozen_string_literal: true

# First-party Rack reverse proxy for PostHog analytics, feature flags, static
# extension bundles (e.g. session recorder), and session replay ingestion.
#
# Runs as a plain Rack endpoint (not an ActionController) so Rails parameter
# parsing and ActionController `Parameters:` logging never touch or log opaque
# base64/form-encoded analytics payloads. Never forwards HCB cookies,
# Authorization headers, or CSRF tokens upstream, rejects Rack::MethodOverride
# verb tampering, and strictly allowlists PostHog paths and response types.
class PosthogProxyEndpoint
  MAX_BODY_BYTES = Rails.configuration.constants[:posthog_proxy_max_bytes]

  ALLOWED_METHODS = %w[GET POST HEAD OPTIONS].freeze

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
    "cache-control" => "cache-control",
    "etag"          => "etag",
    "last-modified" => "last-modified",
    "vary"          => "vary",
  }.freeze

  def call(env)
    return empty_response(404) unless PosthogService.enabled?
    return empty_response(405) if env["rack.methodoverride.original_method"].present? || env["HTTP_X_HTTP_METHOD_OVERRIDE"].present?

    request = ActionDispatch::Request.new(env)
    method = request.request_method
    return empty_response(405) unless ALLOWED_METHODS.include?(method)

    subpath = extract_subpath(request)
    upstream_host = resolve_upstream_host(subpath, method)
    return empty_response(404) unless upstream_host

    return empty_response(413) if request.content_length.to_i > MAX_BODY_BYTES

    body = read_bounded_body(request, method)
    return empty_response(413) if body == :too_large

    upstream_response = forward_request(request, upstream_host, subpath, method, body)
    build_proxy_response(upstream_response, method)
  rescue Faraday::Error => e
    Rails.logger.warn("[posthog-proxy] upstream error: #{e.class}: #{e.message}")
    empty_response(502)
  end

  private

  def empty_response(status)
    [status, { "x-content-type-options" => "nosniff" }, []]
  end

  def extract_subpath(request)
    prefix = PosthogService.proxy_path
    path = request.original_fullpath.to_s.split("?", 2).first.to_s
    return nil unless path.start_with?("#{prefix}/")

    subpath = path.delete_prefix(prefix)
    return nil unless subpath.match?(SAFE_PATH_PATTERN)
    return nil if subpath.include?("..") || subpath.include?("//")

    subpath
  end

  def resolve_upstream_host(subpath, method)
    return nil if subpath.blank?

    if asset_path?(subpath)
      return nil unless %w[GET HEAD].include?(method)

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

  def read_bounded_body(request, method)
    return nil unless method == "POST"

    input = request.body
    input.rewind if input.respond_to?(:rewind)
    raw = input.read(MAX_BODY_BYTES + 1)
    return nil if raw.nil? || raw.empty?
    return :too_large if raw.bytesize > MAX_BODY_BYTES

    raw
  end

  def forward_request(request, upstream_host, subpath, method, body)
    target_path = request.query_string.present? ? "#{subpath}?#{request.query_string}" : subpath

    connection = Faraday.new(url: upstream_host) do |f|
      f.options.open_timeout = 3
      f.options.timeout = 10
    end

    connection.run_request(
      method.downcase.to_sym,
      target_path,
      body,
      forwarded_headers(request)
    )
  end

  def forwarded_headers(request)
    headers = {}
    headers["Content-Type"] = request.headers["Content-Type"] if request.headers["Content-Type"].present?
    headers["Content-Encoding"] = request.headers["Content-Encoding"] if request.headers["Content-Encoding"].present?
    headers["Accept"] = request.headers["Accept"] if request.headers["Accept"].present?
    headers["User-Agent"] = request.user_agent if request.user_agent.present?
    headers["X-Forwarded-For"] = request.remote_ip if request.remote_ip.present?
    headers
  end

  def build_proxy_response(upstream_response, method)
    headers = { "x-content-type-options" => "nosniff" }
    PASSTHROUGH_RESPONSE_HEADERS.each do |upstream_key, response_key|
      value = upstream_response.headers[upstream_key]
      headers[response_key] = value if value.present?
    end

    if method == "HEAD" || upstream_response.body.blank?
      [upstream_response.status, headers, []]
    else
      headers["content-type"] = safe_content_type(upstream_response.headers["content-type"])
      [upstream_response.status, headers, [upstream_response.body]]
    end
  end

  def safe_content_type(raw_content_type)
    mime = raw_content_type.to_s.split(";").first.to_s.strip.downcase
    return raw_content_type if SAFE_RESPONSE_CONTENT_TYPES.include?(mime)

    "application/octet-stream"
  end

end
