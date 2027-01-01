# frozen_string_literal: true

module Api
  module V5
    module Mcp
      # Runs an operation for a tool and gives back what the API answered, as an
      # MCP::Tool::Response.
      class Dispatcher
        MAX_RESULT = 60_000
        MAX_ARGUMENTS = 256.kilobytes
        DEFAULT_LIMIT = 10

        # Who is calling. Made once for each request to /mcp.
        Context = Data.define(:user, :token, :remote_ip, :base_url) do
          def authorization = token.api_authorization
          def api = Authz::ApiAccess.new(token:, resource: nil)
        end

        def initialize(context, tool:)
          @context = context
          @tool = tool
        end

        # `internal` lets hcb_upload_file reach the upload operation, which isn't
        # offered to AI apps itself. No tool argument sets it.
        def call(operation_id, path_params: {}, query: {}, body: nil, file: nil, confirmation_id: nil, fields: nil, internal: false)
          operation = OperationRegistry.find(operation_id.to_s)
          return failure("unknown_operation", "There's no operation #{operation_id.to_s.truncate(80)}. Find one with hcb_api_search.") if operation.nil? || !(operation.mcp? || internal)
          return failure("arguments_too_large", "The arguments are over #{MAX_ARGUMENTS / 1.kilobyte} KB.") if [path_params, query, body].to_json.bytesize > MAX_ARGUMENTS

          status, _, json = request(operation, path_params:, query:, body:, file:, confirmation_id:)
          respond(status, JSON.parse(json), fields)
        rescue InternalRequest::MissingPathParam => e
          failure("missing_path_param", "Send path_params.#{e.name}.")
        rescue Api::V5::Error => e
          result(e.as_json, error: true)
        end

        # The API's own answer: [status, headers, body].
        def request(operation, path_params: {}, query: {}, body: nil, file: nil, confirmation_id: nil)
          charge(operation.rate)
          query = { "limit" => DEFAULT_LIMIT }.merge(query.to_h.stringify_keys) if operation.paginated?

          InternalRequest.call(
            operation, path_params:, query:, body:, file:, headers: headers(operation, confirmation_id), base_url: @context.base_url,
            context: { token: @context.token, transport: :mcp, tool: @tool, confirmation_id:, rate_limited: true, remote_ip: @context.remote_ip }.compact
          )
        end

        def charge(rate_class)
          RateLimiter.check!(rate_class:, authorization: @context.authorization, user: @context.user, ip: @context.remote_ip)
        end

        def failure(code, message) = result({ "error" => { "code" => code, "message" => message } }, error: true)

        def result(data, error: false)
          text = data.to_json
          return failure("result_too_large", "The result is too long. Ask for fewer fields with `fields`, or a smaller `limit`.") if text.length > MAX_RESULT

          ::MCP::Tool::Response.new([{ type: "text", text: }], error:, structured_content: data)
        end

        private

        def headers(operation, confirmation_id)
          # A retry of an approved request gets the first one's answer
          key = "confirmation:#{confirmation_id}" if confirmation_id.present? && operation.method == "POST"

          { "HTTP_IDEMPOTENCY_KEY" => key }.compact
        end

        def respond(status, data, fields)
          return result(data, error: true) if status >= 400

          result(fields.present? ? keep(data, fields.map(&:to_s)) : data)
        end

        def keep(data, fields)
          return data.slice("id", *fields) unless data["data"].is_a?(Array) && data.key?("has_more")

          data.merge("data" => data["data"].map { |item| item.slice("id", *fields) })
        end

      end
    end
  end
end
