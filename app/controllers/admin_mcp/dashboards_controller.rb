# frozen_string_literal: true

module AdminMcp
  # Pages of live data agents made for the person looking (R5). Each panel loads
  # by itself, so a slow or broken one doesn't hold up the rest.
  class DashboardsController < ApplicationController
    helper AdminMcpDashboardsHelper

    before_action :set_dashboard, except: :index

    def index
      authorize! Dashboard, to: :index?
      @dashboards = Dashboard.where(user: current_user).includes(:connection, :panels).order(created_at: :desc)
    end

    def show
      authorize! @dashboard
      @panels = @dashboard.panels.includes(:connection)
    end

    def panel
      authorize! @dashboard, to: :show?
      @panel = @dashboard.panels.find(params[:panel_id])
      @data = @panel.data.check!
      render partial: "admin_mcp/dashboards/panel", locals: { panel: @panel, data: @data, problem: nil }
    rescue Error => e
      # A panel can stop working: HCB's tables change, and so does what its person may see.
      render partial: "admin_mcp/dashboards/panel", locals: { panel: @panel, data: nil, problem: e.message }
    end

    def destroy
      authorize! @dashboard
      @dashboard.destroy!
      redirect_to admin_mcp_dashboards_path, flash: { success: "#{@dashboard.name} is deleted." }
    end

    private

    def set_dashboard
      @dashboard = Dashboard.find(params[:id])
    end

  end
end
