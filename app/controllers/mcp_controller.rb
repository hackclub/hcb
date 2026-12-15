# frozen_string_literal: true

# The HCB MCP server endpoint (Streamable HTTP). The `mcp` gem's transport does
# the protocol work: DNS-rebinding checks, bearer token verification (with
# RFC 6750/9728 challenges pointing clients at our OAuth metadata), and both
# the 2026-07-28 stateless lifecycle and the 2025-11-25 handshake.
#
# A person opening https://hcb.hackclub.com/mcp in a browser is sent to the
# setup instructions on Settings → Integrations instead.
class McpController < ActionController::API
  wrap_parameters false

  before_action :redirect_browsers, only: :handle

  def handle
    context = HcbMcp::RequestContext.new
    transport = MCP::Server::Transports::StreamableHTTPTransport.new(
      HcbMcp::Server.build(context),
      stateless: true,
      serve_subscriptions_listen: false,
      allowed_hosts: [HcbMcp.host],
      # Every request needs a bearer token, which browsers never attach on their own.
      allowed_origins: :any,
      token_verifier: HcbMcp::TokenVerifier.new(context),
      resource_metadata: HcbMcp.protected_resource_metadata,
    )

    status, headers, body = transport.handle_request(request)

    HcbMcp::Onboarding.track(context.user, :connected, application: context.application) if context.authenticated? && status < 400

    headers.each { |name, value| response.headers[name] = value }
    self.status = status
    self.response_body = body
  ensure
    transport&.close
  end

  private

  def redirect_browsers
    return unless request.get? && request.accepts.first&.html? && !request.headers["Accept"].to_s.include?("text/event-stream")

    redirect_to "/my/settings/integrations#mcp"
  end

end
