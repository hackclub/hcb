# frozen_string_literal: true

module Api
  module V5
    # Every v5 request passes the callbacks below in this order, so a caller who
    # fails one check never sees the result of a later one. Resource controllers
    # never add, skip or reorder callbacks. They declare each action with
    # `operation` and fill in `prepare_<action>` and `validate_<action>`.
    class ApplicationController < ActionController::API
      include ActionController::HttpAuthentication::Token::ControllerMethods
      include ActionPolicy::Controller
      include ActiveStorage::SetCurrent
      # So that activities know who did it
      include PublicActivity::StoreController
      include Api::V5::ErrorHandling
      include Api::V5::Operations
      include Api::V5::Authentication
      include Api::V5::RateLimiting
      include Api::V5::ScopeEnforcement
      include Api::V5::RequestValidation
      include Api::V5::Loading
      include Api::V5::Uploads
      include Api::V5::GeneratedFiles
      include Api::V5::Idempotency
      include Api::V5::PaymentLimit
      include Api::V5::Confirmation
      include Api::V5::Pagination
      include Api::V5::RequestLogging

      authorize :user, through: :policy_user
      authorize :api, through: :authz_api_access

      helper Api::V5::ApplicationHelper
      helper_method :allowed_to?, :authorized_scope, :current_operation, :api_access, :policy_user, :policy_for, :expand_names, :feature_enabled?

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

      private

      def assign_request_context
        internal = Api::V5::InternalRequest::ORIGIN.equal?(request.env["hcb.api.origin"])
        request.env.delete_if { |key, _| key.start_with?("hcb.api.") } unless internal

        Current.api_transport = request.env["hcb.api.transport"] || :http
        # Rails draws one beside every PATCH, and the API has none
        raise Api::V5::Error.not_found if request.put?

        tag_request
      end

      # Policies for this API are the app's own, never ones inside Api::V5
      def authorization_namespace = nil

      # Every response gets these, errors included.
      def set_response_headers
        response.headers["Vary"] = [*response.headers["Vary"].to_s.split(/,\s*/), "Authorization"].uniq.join(", ")
        response.headers["Cache-Control"] =
          if @current_operation&.secret? then "no-store"
          elsif request.authorization.present? || current_user then "private, no-store"
          else "public, no-cache"
          end
      end

      def process_action(...)
        super
        set_response_headers
      rescue ActionController::BadRequest, ActionDispatch::Http::Parameters::ParseError
        # Rails reads the parameters for its log before any handler is in place, and
        # refuses text that isn't valid UTF-8 there
        render_api_error(Api::V5::Error.invalid_request)
        set_response_headers
      end

    end
  end
end
