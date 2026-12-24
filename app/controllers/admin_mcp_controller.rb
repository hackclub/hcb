# frozen_string_literal: true

class AdminMcpController < ActionController::API
  class Transport < MCP::Server::Transports::StreamableHTTPTransport
    # Standalone GET streams deliver the legacy resource notifications.
    def delivers_notifications? = true

  end

  MAX_BATCH_ITEMS = 25
  SCOPE = "admin_mcp"
  POLL_INTERVAL = 2
  POLL_COUNT = 15
  STREAM_AUTH_INTERVAL = 0.25
  LOG_FILTERS = [/\Aarguments\z/].freeze
  RESOURCE_METHODS = %w[resources/list resources/templates/list resources/read resources/subscribe resources/unsubscribe].freeze

  before_action :authenticate!, only: :handle

  def protected_resource
    render json: {
      resource: "#{request.base_url}/admin/mcp",
      authorization_servers: [request.base_url],
      bearer_methods_supported: ["header"],
      scopes_supported: [SCOPE],
    }
  end

  def handle
    return stream_updates if request.get? && !request.head? && sse_requested?

    if request.get? || request.head?
      response.headers["Allow"] = "POST, DELETE"
      log_rpc_failure("method_not_allowed", "GET must accept text/event-stream", summary: request.request_method) if @connection
      return head :method_not_allowed
    end

    server = AdminMcp::Server.build(connection: @connection, base_url: request.base_url, session_key:, started_at: @started_at)
    transport = Transport.new(
      server,
      stateless: true,
      enable_json_response: true,
      serve_subscriptions_listen: false,
      dns_rebinding_protection: false
    )

    accept = request.get_header("HTTP_ACCEPT")
    @frame_post_as_sse = request.post? && sse_requested? &&
                         Rack::Utils.q_values(accept.to_s).none? { |type, quality| type.casecmp?("application/json") && quality.positive? }
    if accept.blank? || @frame_post_as_sse
      request.env["HTTP_ACCEPT"] = "application/json, text/event-stream"
    end
    return dispatch_post(transport) if request.post?

    reply = transport.handle_request(request)
    @connection.resource_subscriptions.where(session_key:).delete_all if request.delete? && reply.first == 200
    log_protocol_call("session/delete", error_code: ("invalid_request" if reply.first >= 400)) if request.delete?
    write_transport_response(reply)
  end

  private

  def process_action(...)
    @started_at = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    request.set_header("action_dispatch.parameter_filter", Array(request.get_header("action_dispatch.parameter_filter")) + LOG_FILTERS)
    super
  end

  def sse_requested?
    Rack::Utils.q_values(request.get_header("HTTP_ACCEPT").to_s).any? do |media_type, quality|
      media_type.casecmp?("text/event-stream") && quality.positive?
    end
  end

  def session_key
    request.get_header("HTTP_MCP_SESSION_ID").presence || ""
  end

  def stream_updates
    self.content_type = "text/event-stream"
    response.headers["Cache-Control"] = "no-cache, no-store"
    response.headers["X-Accel-Buffering"] = "no"
    response.headers["Last-Modified"] = Time.current.httpdate

    key = session_key
    base_url = request.base_url
    self.response_body = Enumerator.new do |stream|
      stream << "retry: 1000\n\n"
      POLL_COUNT.times do |index|
        break if index.positive? && !wait_for_next_poll(base_url)

        changes = resource_updates(key, base_url)
        break unless changes

        if changes.empty?
          break unless with_stream_context(base_url) { true }

          stream << ": keep-alive\n\n"
        end
        emitted_all = changes.all? do |uri|
          break false unless with_stream_context(base_url) { |context| AdminMcp::Resources.authorized?(uri, context:) }

          event = { jsonrpc: "2.0", method: "notifications/resources/updated", params: { uri: } }
          stream << "event: message\ndata: #{event.to_json}\n\n"
        end
        break unless emitted_all
      end
    end
  end

  def wait_for_next_poll(base_url)
    (POLL_INTERVAL / STREAM_AUTH_INTERVAL).to_i.times do
      sleep(STREAM_AUTH_INTERVAL)
      return false unless with_stream_context(base_url) { true }
    end
    true
  end

  def resource_updates(session_key, base_url)
    subscriptions = with_stream_context(base_url) do |context|
      subscriptions = @connection.resource_subscriptions.unexpired.where(session_key:).to_a
      unauthorized = subscriptions.reject { |subscription| AdminMcp::Resources.authorized?(subscription.uri, context:) }
      if unauthorized.any?
        @connection.resource_subscriptions.where(id: unauthorized.map(&:id)).delete_all
        next
      end

      subscriptions
    end
    return unless subscriptions

    subscriptions.filter_map do |subscription|
      changed = with_stream_context(base_url) do |context|
        AdminMcp::Resources.authorized?(subscription.uri, context:) && subscription.changed?(context)
      end
      return nil if changed.nil?

      subscription.uri if changed
    end
  end

  def with_stream_context(base_url)
    ActiveRecord::Base.connection_pool.with_connection(prevent_permanent_checkout: true) do
      ActiveRecord::Base.uncached do
        Current.role_at_least_cache = nil
        @connection.reload
        next if @connection.revoked_at? || @connection.user.locked? || (@oauth_token && !@oauth_token.reload.accessible?)

        yield AdminMcp::Context.new(connection: @connection, base_url:)
      end
    end
  rescue ActiveRecord::RecordNotFound
    nil
  end

  def dispatch_post(transport)
    limit = Transport::DEFAULT_MAX_REQUEST_BYTES
    raw = request.body.read(limit + 1).to_s
    return rpc_error("Request body exceeds the size limit", status: 413, summary: Digest::SHA256.hexdigest(raw)) if raw.bytesize > limit

    message = parse_message(raw)
    unless message.is_a?(Array)
      reply = dispatch_rpc(transport, raw, message)
      add_session_header(message, reply)
      return write_transport_response(reply)
    end

    if MCP::Configuration.modern_protocol_version?(request.get_header("HTTP_MCP_PROTOCOL_VERSION"))
      return write_transport_response(dispatch_rpc(transport, raw, message))
    end
    return rpc_error("Batch must contain between 1 and #{MAX_BATCH_ITEMS} messages", status: 400, summary: message.size) unless message.size.between?(1, MAX_BATCH_ITEMS)

    replies = message.filter_map do |entry|
      status, headers, body = dispatch_rpc(transport, entry.to_json, entry)
      return write_transport_response([status, headers, body]) if [406, 415].include?(status)

      add_session_header(entry, [status, headers, body])
      JSON.parse(body.join) if status != 202
    end
    log_protocol_call("json_rpc/batch") unless replies.any? { |reply| reply.key?("error") }
    replies.empty? ? head(:accepted) : write_transport_response([200, { "content-type" => "application/json" }, [replies.to_json]])
  end

  def dispatch_rpc(transport, raw, message)
    reply = transport.handle_request(rack_request(raw))
    status, headers, body = reply
    if status == 202 && (!message.is_a?(Hash) || !message["method"].is_a?(String) || message["method"].blank?)
      id = message["id"] if message.is_a?(Hash) && (message["id"].is_a?(String) || message["id"].is_a?(Numeric))
      invalid_request = { jsonrpc: "2.0", id:, error: { code: -32_600, message: "JSON-RPC method must be a nonblank string" } }
      reply = [200, { "content-type" => "application/json" }, [invalid_request.to_json]]
      status, headers, body = reply
    end
    payload = JSON.parse(body.join) if headers["content-type"]&.start_with?("application/json")
    error = payload["error"] if payload.is_a?(Hash)
    descriptor = rpc_failure(status, error, message)
    if descriptor
      summary = if message.is_a?(Hash)
                  message.except("id")
                else
                  message.nil? ? Digest::SHA256.hexdigest(raw) : message
                end
      log_rpc_failure(*descriptor, summary:)
    elsif message.is_a?(Hash) && RESOURCE_METHODS.include?(message["method"]) && status == 200 && payload.is_a?(Hash) && payload.key?("result")
      log_protocol_call(message["method"])
    end
    reply
  end

  def rpc_failure(status, error, message)
    case status
    when 406 then return ["not_acceptable", "Accept must allow application/json and text/event-stream"]
    when 415 then return ["unsupported_media_type", "Content-Type must be application/json"]
    end
    if status == 400 && error&.fetch("message", "")&.include?("Unsupported protocol version")
      return ["unsupported_protocol_version", "Unsupported MCP-Protocol-Version header"]
    end

    case error&.fetch("code", nil)
    when -32_700 then ["parse_error", "Malformed JSON"]
    when -32_601 then ["method_not_found", "Method not found"]
    when -32_600 then ["invalid_request", "Invalid JSON-RPC 2.0 request"]
    when -32_602
      method = message["method"] if message.is_a?(Hash)
      if method == "tools/call"
        name = message["params"]["name"] if message["params"].is_a?(Hash)
        ["invalid_argument", "Tool name must be a nonblank string"] unless name.is_a?(String) && name.present?
      elsif %w[resources/read resources/subscribe resources/unsubscribe].include?(method)
        ["invalid_argument", "Invalid or unavailable resource for #{method}"]
      end
    else
      ["invalid_request", "MCP transport rejected the request"] if status >= 400
    end
  end

  def log_rpc_failure(code, description, summary:)
    operation = {
      "error_code" => code, "message" => description, "request" => summary,
      "headers" => request.env.slice("HTTP_MCP_PROTOCOL_VERSION", "HTTP_ACCEPT", "CONTENT_TYPE"),
    }
    log_protocol_call("json_rpc", error_code: code, metadata: { validation_message: description, protocol_fingerprint: true }, operation:)
  end

  def log_protocol_call(tool_name, error_code: nil, metadata: {}, operation: nil)
    AdminMcp::BaseTool.log_call_for(context: AdminMcp::Context.new(connection: @connection), tool_name:,
                                    arguments: {}, duration_ms: AdminMcp::BaseTool.elapsed_ms(@started_at), error_code:, metadata:, operation:)
  end

  def parse_message(raw)
    JSON.parse(raw)
  rescue JSON::ParserError
    nil
  end

  def add_session_header(message, reply)
    return unless message.is_a?(Hash) && message["method"] == "initialize" && reply.first == 200
    return unless JSON.parse(reply.last.join).key?("result")

    response.headers["Mcp-Session-Id"] ||= SecureRandom.uuid
  end

  def rack_request(raw)
    Rack::Request.new(request.env.merge("rack.input" => StringIO.new(raw), "CONTENT_LENGTH" => raw.bytesize.to_s))
  end

  def rpc_error(message, status:, summary:)
    log_rpc_failure(status == 413 ? "request_too_large" : "invalid_request", message, summary:)
    payload = { jsonrpc: "2.0", id: nil, error: { code: -32600, message: } }
    write_transport_response([status, { "content-type" => "application/json" }, [payload.to_json]])
  end

  def write_transport_response(reply)
    status, headers, body = reply
    if @frame_post_as_sse && headers["content-type"]&.start_with?("application/json")
      headers = headers.except("content-length").merge("content-type" => "text/event-stream")
      body = ["event: message\ndata: #{body.join}\n\n"]
    end
    self.status = status
    response.headers.merge!(headers)
    self.response_body = body
  end

  def authenticate!
    raw_token = request.authorization&.match(/\ABearer +([^\s]+)\z/i)&.[](1)
    @connection = AdminMcp::Connection.authenticate(raw_token)
    if !@connection && raw_token.present?
      @oauth_token = ApiToken.by_token(raw_token)
      @connection = AdminMcp::Connection.for_oauth_token(@oauth_token)
    end

    unless @connection
      return if request.head? || (request.get? && !sse_requested?)

      response.headers["WWW-Authenticate"] = %(Bearer resource_metadata="#{admin_mcp_protected_resource_metadata_url}", scope="#{SCOPE}")
      return render json: { error: "invalid_token" }, status: :unauthorized
    end

    if request.get_header("HTTP_MCP_SESSION_ID").to_s.bytesize > 128
      log_rpc_failure("invalid_request", "Mcp-Session-Id must be at most 128 bytes", summary: request.request_method)
      return head :bad_request
    end

    @connection.touch(:last_used_at)
    @oauth_token&.touch_last_used_at
  end

end
