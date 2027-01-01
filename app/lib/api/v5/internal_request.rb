# frozen_string_literal: true

module Api
  module V5
    # Calls an operation from inside the app, through the whole v5 controller
    # stack, so it's checked exactly like a request from outside. MCP tools and
    # export jobs use it.
    #
    # What it tells the controller goes in `hcb.api.*` keys of the Rack env. A
    # controller believes them only next to ORIGIN, which is compared by identity,
    # so nothing that arrives from outside can set them.
    module InternalRequest
      ORIGIN = Object.new.freeze

      class MissingPathParam < StandardError
        attr_reader :name

        def initialize(name)
          @name = name
          super("Missing path parameter #{name}")
        end
      end

      module_function

      # Returns [status, headers, body].
      def call(operation, path_params: {}, query: {}, body: nil, file: nil, headers: {}, context: {}, base_url: nil)
        options = { :method => operation.method, "HTTP_ACCEPT" => "application/json", **headers }
        if file
          options[:params] = { file: }
        elsif !operation.get?
          options.merge!(:input => (body || {}).to_json, "CONTENT_TYPE" => "application/json")
        end

        env = Rack::MockRequest.env_for("#{base_url || Rails.application.routes.url_helpers.root_url.chomp("/")}#{path(operation, path_params)}#{query_string(query)}", options)
        env["action_dispatch.request_id"] = SecureRandom.uuid
        env["hcb.api.origin"] = ORIGIN
        context.each { |name, value| env["hcb.api.#{name}"] = value }
        env["action_dispatch.remote_ip"] = context[:remote_ip] if context[:remote_ip]

        status, response_headers, response_body = Rails.application.routes.call(env)
        [status, response_headers, response_body.each.to_a.join]
      ensure
        response_body.close if response_body.respond_to?(:close)
      end

      def path(operation, path_params)
        operation.path_template.gsub(/\{(\w+)\}/) do
          name = Regexp.last_match(1)
          value = path_params[name] || path_params[name.to_sym]
          raise MissingPathParam, name if value.blank?

          ERB::Util.url_encode(value.to_s)
        end
      end

      # Lists are written `a,b`, as the API reads them
      def query_string(query)
        pairs = query.compact.map { |name, value| [name, value.is_a?(Array) ? value.join(",") : value] }
        pairs.any? ? "?#{URI.encode_www_form(pairs)}" : ""
      end
    end
  end
end
