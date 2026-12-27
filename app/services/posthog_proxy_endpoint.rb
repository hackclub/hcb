# frozen_string_literal: true

# First-party Rack reverse proxy for PostHog analytics, static extension bundles
# (e.g. session recorder), and session replay ingestion.
#
# Runs as a plain Rack endpoint (not an ActionController) so Rails parameter
# parsing and ActionController `Parameters:` logging never touch or log opaque
# analytics payloads. Strips HCB cookies, Authorization headers, and CSRF
# tokens, rejects method overrides, and allowlists PostHog paths and MIME types.
class PosthogProxyEndpoint
  MAX_BODY_BYTES = Rails.configuration.constants[:posthog_proxy_max_bytes]
  ALLOWED_METHODS = %w[GET POST HEAD OPTIONS].freeze
  SAFE_PATH_PATTERN = /\A\/[a-zA-Z0-9._\/-]+\z/
  INGESTION_PATH_PREFIXES = %w[
    /e /s /i/v0/e /flags /decide /batch /capture /engage /track
    /api/web_experiments /api/early_access_features
  ].freeze
  SAFE_RESPONSE_CONTENT_TYPES = %w[
    application/json application/javascript text/javascript
    text/plain text/css application/octet-stream
  ].freeze
  PASSTHROUGH_RESPONSE_HEADERS = %w[cache-control etag last-modified vary].freeze
  FORWARDED_REQUEST_HEADERS = %w[Content-Type Content-Encoding Accept].freeze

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
      PosthogService.assets_host if %w[GET HEAD].include?(method)
    elsif INGESTION_PATH_PREFIXES.any? { |prefix| subpath == prefix || subpath == "#{prefix}/" }
      PosthogService.host
    end
  end

  def asset_path?(subpath)
    return true if subpath.start_with?("/static/")
    return false unless /\A\/array\/[^\/]+\/config(?:\.js)?\z/.match?(subpath)

    token = subpath.split("/")[2]
    token.present? && ActiveSupport::SecurityUtils.secure_compare(token, PosthogService.api_key)
  end

  def read_bounded_body(request, method)
    return nil unless method == "POST"

    input = request.body
    input.rewind if input.respond_to?(:rewind)
    raw = input.read(MAX_BODY_BYTES + 1)
    return nil if raw.blank?

    raw.bytesize > MAX_BODY_BYTES ? :too_large : raw
  end

  def forward_request(request, upstream_host, subpath, method, body)
    target_path = request.query_string.present? ? "#{subpath}?#{request.query_string}" : subpath

    Faraday.new(url: upstream_host) do |f|
      f.options.open_timeout = 3
      f.options.timeout = 10
    end.run_request(method.downcase.to_sym, target_path, body, forwarded_headers(request))
  end

  def forwarded_headers(request)
    headers = FORWARDED_REQUEST_HEADERS.each_with_object({}) do |name, acc|
      acc[name] = request.headers[name] if request.headers[name].present?
    end
    headers["User-Agent"] = request.user_agent if request.user_agent.present?
    headers["X-Forwarded-For"] = request.remote_ip if request.remote_ip.present?
    headers
  end

  def build_proxy_response(upstream_response, method)
    headers = { "x-content-type-options" => "nosniff" }
    PASSTHROUGH_RESPONSE_HEADERS.each do |name|
      value = upstream_response.headers[name]
      headers[name] = value if value.present?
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
    SAFE_RESPONSE_CONTENT_TYPES.include?(mime) ? raw_content_type : "application/octet-stream"
  end

end
