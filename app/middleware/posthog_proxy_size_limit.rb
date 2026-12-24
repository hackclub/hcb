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

    if PosthogService.proxy_path?(request.path_info) && oversized?(request, env)
      return [413, { "content-type" => "text/plain" }, []]
    end

    @app.call(env)
  end

  private

  def oversized?(request, env)
    limit = Rails.configuration.constants[:posthog_proxy_max_bytes]
    return true if request.content_length.to_i > limit

    input = env["rack.input"]
    input.respond_to?(:size) && input.size.to_i > limit
  end

end
