# frozen_string_literal: true

module Api
  module V4
    class ApplicationController < ActionController::API
      include ActionController::HttpAuthentication::Token::ControllerMethods
      include Authorization
      include PublicActivity::StoreController
      include ErrorHandling
      include AdminScopeCheckable
      include Pagination

      attr_reader :current_user

      after_action :verify_authorized

      authorize :api, through: :authz_api_access
      # Action Policy registers these only if helper_method exists when it's
      # included, which it doesn't yet on ActionController::API. Views need them.
      helper_method :allowed_to?, :authorized_scope

      before_action :authenticate!
      before_action :set_expand
      before_action :set_paper_trail_whodunnit
      before_action :set_paper_trail_controller_info

      def not_found
        skip_verify_authorized!
        render json: { error: "not_found" }, status: :not_found
      end

      def self.require_oauth2_scope(required_scope, *actions)
        @oauth_requirements ||= Hash.new { |h, k| h[k] = [] }

        actions.each { |action| @oauth_requirements[action.to_sym] << required_scope }
      end

      append_before_action :check_restricted_scopes!

      private

      def info_for_paper_trail
        { api_token_id: current_token&.id }
      end

      # Never nil, so v4 always checks token scopes for staff access.
      def authz_api_access
        Authz::ApiAccess.new(token: current_token, resource: admin_scope_resource)
      end

      def authenticate!
        @current_token = authenticate_with_http_token { |t, _options| ApiToken.find_by(token: t) }
        # MCP tokens only work on the MCP server (McpController)
        if @current_token.nil? || !@current_token.accessible? || @current_token.mcp?
          return render json: { error: "invalid_auth" }, status: :unauthorized
        end

        @current_user = current_token&.user
        current_token.touch_last_used_at
      end

      def require_admin_scope!(level)
        unless can_admin?(level)
          skip_verify_authorized!
          render json: { error: "not_authorized" }, status: :forbidden
        end
      end

      def require_trusted_oauth_app!
        unless current_token&.application&.trusted?
          render json: { error: "not_authorized" }, status: :forbidden
        end
      end

      def check_restricted_scopes!
        # only check scopes for tokens that have the "restricted" scope so as not to break existing apps
        # this can roll out to all tokens later
        return unless current_token&.scopes&.include?("restricted")

        required_scopes = self.class.instance_variable_get(:@oauth_requirements)&.[](action_name.to_sym) || []

        # restricted tokens shouldn't work on actions without explicit scopes (most of them)
        if required_scopes.empty?
          raise Authz::Forbidden
        end

        current_scopes = current_token.scopes || []
        has_required_scopes = required_scopes.all? { |scope| current_scopes.include?(scope) }

        raise Authz::Forbidden unless has_required_scopes
      end

      def set_expand
        @expand = params[:expand].to_s.split(",").map { |e| e.strip.to_sym }
      end

      LEDGER_ENGINE_FLAG = :new_ledger_api_2026_09_28

      def ledger_engine?
        return @ledger_engine if defined?(@ledger_engine)

        @ledger_engine = current_user.present? && Flipper.enabled?(LEDGER_ENGINE_FLAG, current_user)
      end

      def resolve_engine(hcb_code)
        resolve_engines([hcb_code]).first
      end

      def resolve_engines(hcb_codes)
        return hcb_codes unless ledger_engine?

        ActiveRecord::Associations::Preloader.new(records: hcb_codes, associations: :ledger_item).call
        hcb_codes.map { |hcb_code| hcb_code.ledger_item || hcb_code }
      end

      # Ledger items for v4 transaction ids. Those are HCB code ids (`txn_`),
      # but ledger item ids (`lit_`) work too, ahead of v4 moving onto ledger
      # items. Unknown ids are left out.
      def ledger_items_for_transaction_ids(ids)
        ids = Array(ids).compact_blank
        Ledger::Item.where(id: Ledger::Item.where_public_id(ids).select(:id))
                    .or(Ledger::Item.where(id: HcbCode.where_public_id(ids).select(:ledger_item_id)))
      end

      attr_reader :current_token

    end
  end
end
