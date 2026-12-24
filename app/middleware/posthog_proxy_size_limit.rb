# frozen_string_literal: true

# Rejects oversized payloads to the PostHog reverse proxy before
# Rack::MethodOverride parses form-encoded bodies. Mirrors
# McpReceiptUploadSizeLimit.
class PosthogProxySizeLimit
  def initialize(app)
    @app = app
  end

  def call(env)
    request = Rack::Request.new(env)

    if proxy_path?(request.path_info) && request.content_length.to_i > max_bytes
      return [413, { "content-type" => "text/plain" }, []]
    end

    @app.call(env)
  end

  private

  def proxy_path?(path)
    prefix = Rails.configuration.constants[:posthog_proxy_path]
    normalized = ActionDispatch::Journey::Router::Utils.normalize_path(path.to_s)
    normalized == prefix || normalized.start_with?("#{prefix}/")
  end

  def max_bytes
    Rails.configuration.constants[:posthog_proxy_max_bytes]
  end

end
