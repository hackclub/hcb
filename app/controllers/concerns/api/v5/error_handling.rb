# frozen_string_literal: true

module Api
  module V5
    # Renders every exception as { error: { code:, message:, param:, errors: } }.
    # Only the exceptions listed here are the caller's fault. Anything else is a
    # 500 that says nothing about what happened.
    module ErrorHandling
      extend ActiveSupport::Concern

      included do
        # Rails searches rescue_from handlers in reverse definition order
        rescue_from StandardError, with: :render_unexpected_error

        rescue_from ActiveRecord::ConnectionNotEstablished, Redis::BaseConnectionError, Api::V5::Unavailable do |e|
          render_api_error(Api::V5::Error.service_unavailable, exception: e)
        end

        rescue_from ActionDispatch::Http::Parameters::ParseError, ActionController::BadRequest do
          render_api_error(Api::V5::Error.invalid_request)
        end

        # A number too big for its column
        rescue_from ActiveModel::RangeError do
          render_api_error(Api::V5::Error.validation_failed([{ param: nil, code: "out_of_range", message: "A number in this request is too large." }]))
        end

        rescue_from ActionController::ParameterMissing do |e|
          render_api_error(Api::V5::Error.invalid_request("A required parameter is missing.", param: e.param.to_s))
        end

        rescue_from AASM::InvalidTransition do |e|
          render_api_error(Api::V5::Error.invalid_state(e.object))
        end

        rescue_from ActiveRecord::RecordNotUnique, with: :render_not_unique

        rescue_from ActiveRecord::RecordInvalid do |e|
          render_api_error(Api::V5::Error.validation_failed(e.record || [], names: public_param_names))
        end

        rescue_from ActiveModel::ValidationError do |e|
          render_api_error(Api::V5::Error.validation_failed(e.model, names: public_param_names))
        end

        rescue_from Authz::NotAuthorized do
          render_api_error(Api::V5::Error.not_authorized)
        end

        rescue_from ActiveRecord::RecordNotFound do
          render_api_error(Api::V5::Error.not_found)
        end

        rescue_from Api::V5::Error do |e|
          render_api_error(e)
        end
      end

      private

      # Override to map a model attribute, or the name of a unique index, to the
      # public name of its parameter.
      def param_names = {}

      # Attributes the caller may be told about: the ones `param_names` lists,
      # and the ones they sent under the same name.
      def public_param_names
        sent = (v5_params || {}).keys

        sent.index_by { |name| name.to_sym }.merge(param_names)
      end

      def render_not_unique(exception)
        index = exception.cause.try(:result)&.error_field(PG::Result::PG_DIAG_CONSTRAINT_NAME)
        param = param_names[index&.to_sym]
        return render_unexpected_error(exception) if param.nil?

        message = "#{param.to_s.tr(".", " ").humanize} has already been taken."
        render_api_error(Api::V5::Error.validation_failed([{ param: param.to_s, code: "already_exists", message: }]))
      end

      def render_unexpected_error(exception)
        provider_error = Api::V5::ProviderErrors.call(exception)
        return render_api_error(provider_error, exception:) if provider_error

        # Fail the spec instead of hiding a bug in a 500
        raise exception if Rails.env.test?

        render_api_error(Api::V5::Error.internal_error, exception:)
      end

      def render_api_error(error, exception: error)
        Rails.error.report(exception) if error.status >= 500 || Api::V5::ProviderErrors.report?(exception)

        @error_code = error.code
        error.headers.each { |name, value| response.headers[name] = value }
        response.headers["WWW-Authenticate"] = "Bearer" if error.status == 401

        # Not `render`, which refuses to replace a body: a callback can fail after
        # the action has rendered
        self.status = error.status
        self.content_type = "application/json"
        self.response_body = error.to_json
      end
    end
  end
end
