# frozen_string_literal: true

class AdminMcpController < ActionController::API
  TRANSPORT = MCP::Server::Transports::StreamableHTTPTransport
  MAX_BATCH_ITEMS = 25

  before_action :authenticate!, only: :handle, unless: -> { request.get? || request.head? }

  def protected_resource
    render json: {
      resource: "#{request.base_url}/admin/mcp",
      bearer_methods_supported: ["header"],
      scopes_supported: ["admin_mcp"],
    }
  end

  def handle
    if request.get? || request.head?
      response.headers["Allow"] = "POST, DELETE"
      return head :method_not_allowed
    end

    server = AdminMcp::Server.build(connection: @connection, base_url: request.base_url)
    transport = TRANSPORT.new(
      server,
      stateless: true,
      enable_json_response: true,
      serve_subscriptions_listen: false,
      dns_rebinding_protection: false
    )

    accept = request.get_header("HTTP_ACCEPT")
    if accept.blank? || (request.post? && accept.strip == "text/event-stream")
      request.env["HTTP_ACCEPT"] = "application/json, text/event-stream"
    end
    return dispatch_post(transport) if request.post?

    write_transport_response(transport.handle_request(request))
  end

  private

  def dispatch_post(transport)
    limit = TRANSPORT::DEFAULT_MAX_REQUEST_BYTES
    raw = request.body.read(limit + 1).to_s
    return rpc_error("Request body exceeds the size limit", status: 413) if raw.bytesize > limit

    message = parse_message(raw)
    unless message.is_a?(Array)
      reply = transport.handle_request(rack_request(raw))
      add_session_header(message, reply)
      return write_transport_response(reply)
    end

    if MCP::Configuration.modern_protocol_version?(request.get_header("HTTP_MCP_PROTOCOL_VERSION"))
      return write_transport_response(transport.handle_request(rack_request(raw)))
    end
    return rpc_error("Batch must contain between 1 and #{MAX_BATCH_ITEMS} messages", status: 400) unless message.size.between?(1, MAX_BATCH_ITEMS)

    replies = message.filter_map do |entry|
      status, headers, body = transport.handle_request(rack_request(entry.to_json))
      return write_transport_response([status, headers, body]) if [406, 415].include?(status)

      add_session_header(entry, [status, headers, body])
      JSON.parse(body.join) if status != 202
    end
    replies.empty? ? head(:accepted) : render(json: replies)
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

  def rpc_error(message, status:)
    render json: { jsonrpc: "2.0", id: nil, error: { code: -32600, message: } }, status:
  end

  def write_transport_response(reply)
    status, headers, body = reply
    self.status = status
    response.headers.merge!(headers)
    self.response_body = body
  end

  def authenticate!
    raw_token = request.authorization&.match(/\ABearer +([^\s]+)\z/i)&.[](1)
    @connection = AdminMcp::Connection.authenticate(raw_token)

    unless @connection
      response.headers["WWW-Authenticate"] = %(Bearer resource_metadata="#{admin_mcp_protected_resource_metadata_url}", scope="admin_mcp")
      return render json: { error: "invalid_token" }, status: :unauthorized
    end

    @connection.touch(:last_used_at)
  end

end
