# frozen_string_literal: true

module Admin
  class BaseController < ApplicationController
    skip_after_action :verify_authorized # do not force pundit
    before_action :signed_in_admin

    layout "admin"

    include SetGovernanceRequestContext
    include Admin::TransferApprovable

    private

    # Screens that open in a popover (process screens, ledger audits, event
    # groups) render as a bare turbo frame there, and as a full page when
    # visited directly, which is where the popover's pop-out link goes.
    def render_popover_screen
      render(layout: !turbo_frame_request?)
    end

  end
end
