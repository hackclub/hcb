# frozen_string_literal: true

module AdminMcp
  class ConnectionsController < BaseController
    before_action :set_connection, only: [:update, :disconnect]

    def index
      load_index_state
    end

    # Only a person signed in to HCB can update their agent's settings.
    def update
      permitted = params.require(:connection).permit(:name, :pretend_is_not_admin)
      @connection.name = permitted[:name] if permitted.key?(:name)
      @connection.pretend_is_not_admin = ActiveModel::Type::Boolean.new.cast(permitted[:pretend_is_not_admin]) if permitted.key?(:pretend_is_not_admin)

      if params[:action_policies].is_a?(ActionController::Parameters) || params[:action_policies].is_a?(Hash)
        policies = {}
        params[:action_policies].to_unsafe_h.each do |action_name, mode|
          next if mode.blank?

          policies[action_name.to_s] = mode.to_s
        end
        @connection.action_policies = policies
      end

      if params[:record_scopes].is_a?(ActionController::Parameters) || params[:record_scopes].is_a?(Hash)
        raw_scopes = params[:record_scopes].to_unsafe_h
        scopes = {}

        # Keep existing selections and add the organization chosen in HCB's search box.
        selection = Array(raw_scopes["selected_event_ids"]).compact_blank
        return invalid_scope unless selection.all? { |id| id.to_s.match?(/\A[1-9]\d*\z/) }

        ids = selection.map(&:to_i)
        organizations = current_user.auditor? ? Event.all : current_user.events
        existing_ids = @connection.scoped_ids_for(:event_ids)
        additions = ids - existing_ids
        return invalid_scope unless (additions - organizations.where(id: additions).pluck(:id)).empty?

        raw_scopes["event_ids"].to_s.split(/[\s,]+/).compact_blank.each do |token|
          event = token.match?(/\A\d+\z/) ? organizations.find_by(id: token) : organizations.find_by("LOWER(slug) = ?", token.downcase)
          return invalid_scope unless event

          ids << event.id
        end
        scopes["event_ids"] = ids.uniq if ids.any?

        %w[card_grant_ids contract_ids].each do |key|
          values = raw_scopes[key].to_s.split(/[\s,]+/).compact_blank
          return invalid_scope unless values.all? { |value| value.match?(/\A[1-9]\d*\z/) }

          scopes[key] = values.map(&:to_i).uniq if values.any?
        end
        @connection.record_scopes = scopes
      end

      if @connection.save
        redirect_to admin_mcp_connections_path, notice: "Updated settings for '#{@connection.name}'."
      else
        load_index_state
        flash.now[:error] = @connection.errors.full_messages.to_sentence
        render :index, status: :unprocessable_entity
      end
    end

    # One-click disconnect stops new actions immediately and cancels pending requests.
    def disconnect
      @connection.disconnect!(actor: current_user)
      redirect_to admin_mcp_connections_path, notice: "Disconnected '#{@connection.name}', revoked its access, and canceled pending requests."
    end

    private

    def invalid_scope
      redirect_to admin_mcp_connections_path, flash: { error: "No changes saved. Check the organization and enter only numbers for grants and contracts." }
    end

    def set_connection
      @connection = AdminMcp::Connection.where(user: current_user).find(params[:id])
    end

    def load_index_state
      @connections = AdminMcp::Connection.where(user: current_user).includes(:api_token).order(created_at: :desc)
      @actions_by_category = AdminMcpService::ActionRegistry.requestable.group_by(&:category)
      scoped_ids = @connections.flat_map { |c| c.scoped_ids_for(:event_ids) }.uniq
      organizations = current_user.auditor? ? Event.all : current_user.events
      @scoped_events_by_id = organizations.where(id: scoped_ids).index_by(&:id)
      @event_choices = organizations.order(:name) unless current_user.auditor?
    end

  end
end
