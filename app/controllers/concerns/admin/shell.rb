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

    included do
      class_attribute :admin_shell_actions, instance_writer: false, default: [].freeze
    end

    class_methods do
      def admin_shell(only:)
        self.admin_shell_actions = Array(only).map(&:to_s).freeze
        # A method, not a proc: a layout proc replaces turbo-rails' own
        # (`"turbo_rails/frame" if turbo_frame_request?`), so frame requests
        # would get the whole application layout.
        layout :admin_shell_layout
      end
    end

    private

    # nil falls back to the controller's usual layout.
    def admin_shell_layout
      "admin" if action_name.in?(admin_shell_actions) && !turbo_frame_request? && allowed_to?(:view_admin_sidebar?, :staff)
    end

  end
end
