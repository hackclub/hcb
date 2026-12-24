# frozen_string_literal: true

module Admin
  # Admin pages served by controllers outside the admin namespace (the "Old
  # tools" in the admin sidebar, a user's admin settings). With the admin
  # redesign flag on, the listed actions render their `+sidebar` template in
  # the admin shell; with it off, they render exactly as before.
  #
  # Only for someone signed in as an auditor: an admin pretending not to be
  # one keeps the regular layout, which is where they turn pretending off.
  #
  # Turbo frame requests keep their frame layout, but still get the variant,
  # so a frame loaded from a `+sidebar` page renders its `+sidebar` template.
  #
  # Delete along with Admin::SidebarLayout once the flag is on for everyone,
  # giving these actions `layout "admin"` instead.
  module SidebarShell
    extend ActiveSupport::Concern

    class_methods do
      def admin_sidebar_shell(only:)
        before_action :set_admin_sidebar_shell, only: Array(only)
        layout :admin_sidebar_shell_layout
      end
    end

    private

    def admin_sidebar_shell?
      @admin_sidebar_shell == true
    end

    def set_admin_sidebar_shell
      return unless allowed_to?(:view_admin_sidebar?, :staff) && Admin::SidebarLayout.enabled_for?(current_user)

      @admin_sidebar_shell = true
      request.variant = :sidebar
    end

    # nil falls back to the controller's usual layout.
    def admin_sidebar_shell_layout
      "admin" if admin_sidebar_shell? && !turbo_frame_request?
    end

  end
end
