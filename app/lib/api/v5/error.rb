# frozen_string_literal: true

module Api
  module V5
    # A failure the API reports to the caller. `message` is shown to them, so it
    # never holds exception text or internal names. On a 422 it's written for an
    # end user.
    class Error < StandardError
      # ActiveModel error types to the `code` of an entry in `errors`.
      ENTRY_CODES = {
        blank: "missing",
        taken: "already_exists",
        too_long: "too_long",
        too_short: "too_short",
        greater_than: "out_of_range",
        greater_than_or_equal_to: "out_of_range",
        less_than: "out_of_range",
        less_than_or_equal_to: "out_of_range",
      }.freeze

      attr_reader :status, :code, :param, :extra, :errors

      # `errors` is a list of { param:, code:, message: }. `extra` holds the
      # fields a code adds of its own, like `required_scope`.
      def initialize(status, code, message, param: nil, errors: nil, **extra)
        super(message)
        @status = status
        @code = code
        @param = param
        @errors = errors
        @extra = extra
      end

      # Sent with the response, like Retry-After.
      def headers = @headers ||= {}

      def as_json(*)
        { error: { code:, message:, param:, errors: errors&.map(&:compact).presence, **extra }.compact }.as_json
      end

      class << self
        def invalid_request(message = "The request is malformed.", param: nil, errors: nil, status: 400)
          new(status, "invalid_request", message, param:, errors:)
        end

        # From a list of { param:, code:, message: }.
        def invalid_request_entries(entries)
          first = entries.first

          invalid_request(first[:message], param: first[:param], errors: (entries if entries.pluck(:param).uniq.many?))
        end

        def invalid_auth
          new(401, "invalid_auth", "Send a valid token in the Authorization header.")
        end

        def insufficient_scope(required_scope)
          new(403, "insufficient_scope", "This token needs the #{required_scope} scope.", required_scope:)
        end

        def rate_limited(retry_after:, anonymous: false)
          message = "Too many requests. Try again in #{retry_after} seconds."
          message += " Requests with a token have a higher limit." if anonymous
          new(429, "rate_limited", message).tap { |error| error.headers["Retry-After"] = retry_after.to_s }
        end

        def not_authorized
          new(403, "not_authorized", "You are not allowed to do this.")
        end

        def not_found(param: nil)
          new(404, "not_found", "The resource does not exist, or you can't see it.", param:)
        end

        # A record's status is included only under its public name, `api_status`.
        def invalid_state(record = nil)
          new(422, "invalid_state", "This can't be done in its current state.", status: record.try(:api_status))
        end

        # Takes a record (or anything with ActiveModel errors), or a list of
        # { param:, code:, message: }.
        #
        # `names` maps model attributes to public parameter names. An attribute
        # that isn't in it is reported without a `param`.
        def validation_failed(record_or_entries, names: {})
          entries = record_or_entries.respond_to?(:errors) ? entries_for(record_or_entries, names) : Array(record_or_entries)
          first = entries.first || { message: "Something in this request isn't valid." }
          errors = entries if entries.pluck(:param).uniq.many?

          new(422, "validation_failed", first[:message], param: first[:param], errors:)
        end

        def provider_declined
          new(422, "provider_declined", "The payment or card provider declined this.")
        end

        def internal_error
          new(500, "internal_error", "Something went wrong on our end.")
        end

        def service_unavailable
          new(503, "service_unavailable", "A service we depend on is temporarily unavailable. Try again later.")
        end

        private

        def entries_for(record, names)
          record.errors.map do |error|
            param = names[error.attribute]&.to_s
            { param:, code: entry_code(error), message: sentence(error, param) }
          end
        end

        def entry_code(error)
          return "out_of_range" if error.type == :inclusion && error.options[:value].is_a?(Numeric)

          ENTRY_CODES.fetch(error.type, "invalid")
        end

        # Names the public parameter when it's called something else on the model.
        def sentence(error, param)
          renamed = param && param != error.attribute.to_s
          message = renamed ? "#{param.tr(".", " ").humanize} #{error.message}" : error.full_message

          message.match?(/[.!?]\z/) ? message : "#{message}."
        end

      end

    end
  end
end
