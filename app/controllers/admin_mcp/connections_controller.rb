# frozen_string_literal: true

module AdminMcp
  # Someone's agents: what each may do (R6), what it did (A13), and stopping it
  # (A14). Nothing here can be reached with an agent's token.
  class ConnectionsController < ApplicationController
    helper AdminMcpConnectionsHelper

    before_action :refuse_impersonation, except: [:index, :show]
    before_action :set_connection, only: [:show, :update, :disconnect]

    def index
      authorize! Connection, to: :index?
      @connections = Connection.where(user: current_user).order(Arel.sql("disconnected_at IS NOT NULL"), last_used_at: :desc)
      @others = allowed_to?(:open_admin_pages?, :staff) ? Connection.active.where.not(user: current_user).includes(:user).order(last_used_at: :desc).limit(50) : []
    end

    def show
      authorize! @connection
      load_activity
    end

    # A token for an agent that runs with nobody there to sign it in.
    def create
      authorize! Connection, to: :create?
      return unless enforce_sudo_mode
      return redirect_to(admin_mcp_connections_path, flash: { error: "Give the agent a name." }) if params[:name].blank?

      token = OauthApplication.create_token!(user: current_user, name: params[:name])
      @token = token.plaintext_token
      @connection = Connection.for_token!(token)
      response.headers["Cache-Control"] = "no-store"
      render :created
    end

    def update
      authorize! @connection
      return unless enforce_sudo_mode

      settings = params.expect(connection: [:name, :pretend_is_not_admin, { action_rules: Actions.list.map(&:kind), record_limits: Connection::LIMITS }])
      limits = (settings[:record_limits] || {}).to_h.to_h { |kind, text| [kind, ids(kind, text)] }.compact_blank
      @connection.update!(name: settings[:name], pretend_is_not_admin: settings[:pretend_is_not_admin], action_rules: settings[:action_rules].to_h.compact_blank, record_limits: limits)
      redirect_to admin_mcp_connection_path(@connection), flash: { success: "Saved" }
    rescue Error, ActiveRecord::RecordInvalid => e
      redirect_to admin_mcp_connection_path(@connection), flash: { error: e.message }
    end

    def disconnect
      authorize! @connection
      @connection.disconnect! if @connection.active?
      redirect_to admin_mcp_connections_path, flash: { success: "#{@connection.name} is disconnected, and what it was waiting on is canceled." }
    end

    private

    def set_connection
      @connection = Connection.find(params[:id])
    end

    def load_activity
      @actions = @connection.actions.includes(:approved_by, :undone_by, submission: :connection).reorder(id: :desc).limit(50)
      # Calls quote what its person asked for, so only they see them.
      @calls = @connection.user == current_user ? @connection.calls.order(id: :desc).limit(25) : []
    end

    # Ids, slugs or links, separated by spaces or new lines.
    def ids(kind, text)
      text.to_s.split(/[\s,]+/).compact_blank.map do |entry|
        next entry.to_i if entry.match?(/\A\d+\z/)
        next Event.friendly.find_by_friendly_id(entry).id if kind == "organizations" && entry.exclude?("/")

        PublicId.resolve(entry)
      rescue ActiveRecord::RecordNotFound
        raise Error, "HCB couldn't find #{entry}. Nothing was saved."
      end.uniq
    end

    def refuse_impersonation
      return unless current_session&.impersonated?

      skip_verify_authorized!
      redirect_to admin_mcp_connections_path, flash: { error: "You can't change someone's agents while impersonating them." }
    end

  end
end
