# frozen_string_literal: true

module Admin
  # The admin redesign reviews transfers in a popover, so approving one should
  # go back to wherever the admin came from. Without the redesign's flag, keep
  # redirecting to the process screen as before.
  #
  # Once the flag is on for everyone, replace calls with `redirect_back_or_to`.
  module ReviewRedirect
    extend ActiveSupport::Concern

    private

    def redirect_after_review(fallback, **options)
      if Admin::SidebarLayout.enabled_for?(current_user)
        redirect_back_or_to(fallback, **options)
      else
        redirect_to(fallback, **options)
      end
    end

    # Process screens render as a bare frame inside the redesign's popover.
    def render_process_screen
      render(layout: !(Admin::SidebarLayout.enabled_for?(current_user) && turbo_frame_request?))
    end

  end
end
