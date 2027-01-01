# frozen_string_literal: true

module Api
  module V5
    # Every v5 request passes the callbacks below in this order, so a caller who
    # fails one check never sees the result of a later one. Resource controllers
    # never add, skip or reorder callbacks. They declare each action with
    # `operation`.
    class ApplicationController < ActionController::API
      include ActionController::HttpAuthentication::Token::ControllerMethods
      include ActionPolicy::Controller
      include Api::V5::ErrorHandling
      include Api::V5::Operations
      include Api::V5::RequestValidation

      # Marks a request built in-process by the MCP dispatcher. It's compared by
      # identity, so nothing that arrives from outside can match it.
      MCP_ORIGIN = Object.new.freeze

      # `policy_user` and `authz_api_access` aren't defined yet, on purpose: a
      # policy check raises until they are. A nil `api` would mean "on the web",
      # where policies don't look at token scopes.
      authorize :user, through: :policy_user
      authorize :api, through: :authz_api_access

      helper_method :allowed_to?, :authorized_scope, :current_operation, :api_access

      before_action :assign_request_context
      before_action :authenticate!
      before_action :rate_limit!
      before_action :enforce_scope!
      before_action :parse_and_validate_request!
      before_action :set_paper_trail_whodunnit
      before_action :prepare_operation!
      before_action :idempotency_replay!
      before_action :validate_operation!
      before_action :enforce_payment_limit!
      before_action :require_confirmation!
      around_action :record_idempotent_result
      after_action :verify_authorized
      after_action :verify_list_scoped
      after_action :set_response_headers

      private

      def assign_request_context
        from_dispatcher = MCP_ORIGIN.equal?(request.env["hcb.mcp.origin"])
        request.env.delete_if { |key, _| key.start_with?("hcb.mcp.") } unless from_dispatcher

        Current.api_transport = request.env["hcb.mcp.dispatch"] ? :mcp : :http
        # Rails draws one beside every PATCH, and the API has none
        raise Api::V5::Error.not_found if request.put?
      end

      # Errors call this too, so every response has these headers.
      def set_response_headers
        response.headers["Vary"] = [*response.headers["Vary"].to_s.split(/,\s*/), "Authorization"].uniq.join(", ")
        response.headers["Cache-Control"] = request.authorization.present? ? "private, no-store" : "public, no-cache"
      end

      # Rails reads the parameters for its log before any handler is in place, and
      # refuses text that isn't valid UTF-8 there.
      def process_action(...)
        super
      rescue ActionController::BadRequest, ActionDispatch::Http::Parameters::ParseError
        render_api_error(Api::V5::Error.invalid_request)
      end

      # Checks that aren't built yet. Delete a stub when including the concern
      # that implements it, or the stub wins.
      def authenticate! = nil
      def rate_limit! = nil
      def enforce_scope! = nil
      def prepare_operation! = nil
      def idempotency_replay! = nil
      def validate_operation! = nil
      def enforce_payment_limit! = nil
      def require_confirmation! = nil
      def record_idempotent_result = yield
      def verify_list_scoped = nil

    end
  end
end
