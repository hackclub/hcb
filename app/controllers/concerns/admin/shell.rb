# frozen_string_literal: true

module Admin
  # Admin pages served by controllers outside the admin namespace (OPDRs,
  # common documents, the "Old tools" in the admin sidebar, a user's admin
  # settings). The listed actions render in the admin shell.
  #
  # Only for someone signed in as an auditor: an admin pretending not to be
  # one keeps the regular layout, which is where they turn pretending off.
  #
  # Turbo frame requests keep their frame layout.
  module Shell
    extend ActiveSupport::Concern

    class_methods do
      def admin_shell(only:)
        actions = Array(only).map(&:to_s)
        # nil falls back to the controller's usual layout.
        layout -> { "admin" if actions.include?(action_name) && allowed_to?(:view_admin_sidebar?, :staff) && !turbo_frame_request? }
      end
    end

  end
end
