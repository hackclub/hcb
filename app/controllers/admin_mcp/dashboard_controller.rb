# frozen_string_literal: true

module AdminMcp
  class DashboardController < BaseController
    def index
      @pending_requests = visible_requests.awaiting_review.order(:expires_at, :id).limit(6)
      @recent_requests = visible_requests.where.not(status: "pending").order(updated_at: :desc).limit(5)
      @connections = AdminMcp::Connection.where(user: current_user).active.includes(:api_token).order(created_at: :desc).select(&:active?)
    end

  end
end
