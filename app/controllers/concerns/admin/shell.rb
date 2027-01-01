# frozen_string_literal: true

module Admin
  # Renders actions outside the admin namespace in the admin layout. Admins
  # pretending not to be one keep the regular layout, to turn pretending off.
  module Shell
    extend ActiveSupport::Concern

    included do
      class_attribute :admin_shell_actions, instance_writer: false, default: [].freeze
    end

    class_methods do
      def admin_shell(only:)
        self.admin_shell_actions = Array(only).map(&:to_s).freeze
        # A method, not a proc, which would replace turbo-rails' own layout proc
        # and give frame requests the whole application layout.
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
