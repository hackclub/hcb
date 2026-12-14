# frozen_string_literal: true

module Api
  module V5
    class ApplicationController < ActionController::API
      include Pundit::Authorization
      include Api::V4::ErrorHandling

      class InvalidAuthentication < StandardError; end
      class InvalidOperation < StandardError; end

      class_attribute :access_rules, instance_accessor: false, default: {}.freeze

      wrap_parameters false
      before_action :disable_caching
      before_action :authenticate_and_check_scope!
      before_action :set_paper_trail_whodunnit

      rescue_from InvalidAuthentication do
        response.headers["WWW-Authenticate"] = "Bearer"
        render json: { error: "invalid_auth" }, status: :unauthorized
      end

      rescue_from ActiveRecord::RecordNotFound do
        render json: { error: "resource_not_found" }, status: :not_found
      end

      rescue_from InvalidOperation, ActionDispatch::Http::Parameters::ParseError do |error|
        message = error.is_a?(InvalidOperation) ? error.message : "Invalid JSON body"
        render json: { error: "invalid_operation", messages: [message] }, status: :bad_request
      end

      def self.require_access(action, scope:, anonymous: false)
        self.access_rules = access_rules.merge(action.to_s => [scope, anonymous].freeze).freeze
      end

      private

      attr_reader :current_user

      def authenticate_and_check_scope!
        scope, allow_anonymous = self.class.access_rules.fetch(action_name) do
          raise Pundit::NotAuthorizedError
        end

        header = request.headers["Authorization"]
        return if header.nil? && allow_anonymous

        secret = /\ABearer +([^\s,]+)\z/i.match(header.to_s)&.[](1)
        raise InvalidAuthentication if secret.nil?

        @current_token = ApiToken.accessible.includes(:user).find_by(token: secret)
        @current_user = @current_token&.user
        raise InvalidAuthentication if current_user.nil? || current_user.locked?

        require_scope!(scope)
        @current_token.touch_last_used_at
      end

      def require_scope!(scope)
        raise Pundit::NotAuthorizedError unless @current_token&.scopes&.include?(scope)
      end

      def policy_actor(resource:, operation:)
        return unless current_user

        ApiAdminContext.new(current_user, @current_token, resource:, operation:, allow_broad_scopes: false)
      end

      def disable_caching
        response.headers["Cache-Control"] = "no-store"
      end

    end
  end
end
