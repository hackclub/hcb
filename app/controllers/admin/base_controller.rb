# frozen_string_literal: true

module Admin
  class BaseController < ApplicationController
    skip_verify_authorized
    before_action :signed_in_admin

    layout "admin"

    include SetGovernanceRequestContext
    include Admin::TransferApprovable

    private

    # A bare turbo frame inside a popover, and a full page when visited directly
    # (the popover's pop-out link).
    def render_popover_screen
      render(layout: !turbo_frame_request?)
    end

  end
end
