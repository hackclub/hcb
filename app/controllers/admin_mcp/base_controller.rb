# frozen_string_literal: true

module AdminMcp
  # Browser-only control plane for HCB Admin MCP.
  # Runs inside a real browser User::Session (never callable via MCP bearer token),
  # sets Governance::RequestContext so HCB's real transfer governance runs unchanged,
  # and renders inside HCB's native Admin SidebarLayout for staff (or HCB's standard
  # application layout for non-admin approvers / admins pretending not to be admins).
  class BaseController < ApplicationController
    skip_verify_authorized
    include SetGovernanceRequestContext

    helper AdminTablesHelper
    helper AdminReviewHelper
    helper AdminMcpHelper

    layout :resolve_layout

    before_action :require_real_session!
    before_action :set_admin_sidebar_variant

    helper_method :admin_sidebar_layout?

    private

    def visible_requests
      scope = current_user.auditor? ? AdminMcp::Request.all : AdminMcp::Request.where(requester: current_user)
      scope.includes(:requester, :approver, connection: [:user, :api_token])
    end

    def resolve_layout
      current_user&.auditor? ? "admin" : "application"
    end

    def admin_sidebar_layout?
      current_user&.auditor? && true
    end

    def set_admin_sidebar_variant
      return unless admin_sidebar_layout?

      request.variant = :sidebar
      lookup_context.variants = [:sidebar]
    end

    def require_real_session!
      if current_session&.impersonated?
        redirect_to root_path, flash: { error: "Admin MCP settings and approvals cannot be accessed during user impersonation." }
      end
    end

  end
end
