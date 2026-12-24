# frozen_string_literal: true

module AdminMcp
  class SettingsController < ApplicationController
    protect_from_forgery with: :exception

    layout "admin_mcp"
    before_action :authorize_settings

    def index
      load_settings
    end

    def create_connection
      settings = connection_settings
      @new_connection, @raw_token = Connection.generate_for(user: current_user, **settings)
      load_settings
      render :index, status: :created
    rescue ActiveRecord::RecordInvalid, ArgumentError
      render_settings_error
    end

    def update_connection
      connection = connections.find(params[:id])
      connection.with_lock { connection.update!(connection_settings) }
      redirect_to admin_mcp_settings_path, notice: "Connection updated.", status: :see_other
    rescue ActiveRecord::RecordInvalid, ArgumentError
      render_settings_error
    end

    def disconnect_connection
      connections.find(params[:id]).disconnect!
      redirect_to admin_mcp_settings_path, notice: "Connection disconnected.", status: :see_other
    end

    def undo_audit_log
      audit_log = AuditLog.where(user: current_user).find(params[:id])
      ActionRegistry.undo_audit_log!(audit_log, acting_user: current_user)
      redirect_to admin_mcp_settings_path, notice: "Action undone.", status: :see_other
    rescue ArgumentError, ActiveRecord::RecordNotFound, ActiveRecord::RecordInvalid
      redirect_to admin_mcp_settings_path, alert: "This action could not be undone.", status: :see_other
    end

    private

    def authorize_settings
      authorize! current_user, to: :show?
      raise Authz::Forbidden if current_session.impersonated? || current_user.locked?

      response.headers["Cache-Control"] = "no-store"
    end

    def connections = Connection.where(user: current_user)

    def load_settings
      @connections = connections.order(id: :desc)
      @audit_logs = AuditLog.where(user: current_user).includes(:connection, :user, :approved_by_user, :approval_item).order(id: :desc).page(params[:audit_page]).per(50)
      calls = ToolCallLog.where(user: current_user)
      @tool_calls = calls.includes(:connection).order(id: :desc).limit(50)
      @friction = FrictionAnalyzer.analyze(FrictionAnalyzer.recent(calls))
      @capability_gaps = calls.where("metadata @> ?", { capability_gap: true }.to_json).order(id: :desc).page(params[:gaps_page]).per(25)
      @pending_proposals = if current_user.admin?
                             ApprovalBatch.server_improvement.pending.where(requested_by_user: current_user)
                                          .includes(:items).order(id: :desc).page(params[:proposals_page]).per(25)
                           end
    end

    def connection_settings
      fields = params.expect(connection: [:name, :pretend_is_not_admin, :action_permissions, :scoped_records, { permissions: {}, scopes: {} }])
      settings = fields.slice(:name, :pretend_is_not_admin).to_h.symbolize_keys
      %i[action_permissions scoped_records].each do |key|
        settings[key] = parse_object(fields[key]) if fields.key?(key)
      end
      settings[:action_permissions] = structured_settings(:permissions).compact_blank if params[:connection].key?(:permissions)
      if params[:connection].key?(:scopes)
        settings[:scoped_records] = structured_settings(:scopes).compact_blank.transform_values do |value|
          next [] if value == "none"

          value.split(",", -1).map do |id|
            raise ArgumentError unless id.strip.match?(/\A[0-9]+\z/)

            Integer(id, 10)
          end.uniq
        end
      end
      settings
    end

    def structured_settings(key)
      fields = params[:connection][key]
      raise ArgumentError unless fields.is_a?(ActionController::Parameters) && fields.values.all?(String)

      fields.to_unsafe_h
    end

    def parse_object(value)
      object = value.blank? ? {} : JSON.parse(value)
      raise ArgumentError unless object.is_a?(Hash)

      object
    rescue JSON::ParserError
      raise ArgumentError, "Expected a JSON object"
    end

    def render_settings_error
      flash.now[:alert] = "Check the connection name, permissions, and record scopes."
      load_settings
      render :index, status: :unprocessable_content
    end

  end
end
