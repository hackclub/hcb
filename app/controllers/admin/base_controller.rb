# frozen_string_literal: true

module Admin
  class BaseController < ApplicationController
    skip_after_action :verify_authorized # do not force pundit
    before_action :signed_in_admin

    include Admin::SidebarLayout

    include SetGovernanceRequestContext
    include Admin::TransferApprovable

    private

    # The admin area is open to auditors (read-only); use this as a
    # before_action on anything that changes data.
    def require_admin
      return if admin_signed_in?

      respond_to do |format|
        format.html { redirect_to root_path, flash: { error: "Only admins can do that." } }
        format.any { render json: { status: "forbidden", message: "Only admins can do that." }, status: :forbidden }
      end
    end

  end
end
