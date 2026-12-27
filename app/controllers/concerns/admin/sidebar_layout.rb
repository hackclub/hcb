# frozen_string_literal: true

module Admin
  # The admin redesign (sidebar layout on application.css) rolls out behind a
  # flag. With it on, requests get the `:sidebar` variant, so Rails renders
  # `foo.html+sidebar.erb` where one exists and `foo.html.erb` otherwise.
  # With it off, every admin page renders exactly as it did before.
  #
  # Once the flag is on for everyone: move each `+sidebar` template over its
  # original, swap `Admin::SidebarNav` in for `Admin::Nav`, delete admin.scss,
  # and delete this concern.
  module SidebarLayout
    extend ActiveSupport::Concern

    FLAG = :admin_sidebar_layout_2026_12_09

    def self.enabled_for?(user)
      user.present? && Flipper.enabled?(FLAG, user)
    end

    included do
      layout "admin"
      before_action :set_admin_sidebar_variant
      helper_method :admin_sidebar_layout?
    end

    private

    def admin_sidebar_layout?
      return @admin_sidebar_layout if defined?(@admin_sidebar_layout)

      @admin_sidebar_layout = SidebarLayout.enabled_for?(current_user)
    end

    def set_admin_sidebar_variant
      return unless admin_sidebar_layout?

      request.variant = :sidebar
      # So partials rendered inside an action (e.g. into a turbo stream) pick
      # the variant too, not only the final `render`.
      lookup_context.variants = [:sidebar]
    end

  end
end
