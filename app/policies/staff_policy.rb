# frozen_string_literal: true

# Staff UI that isn't about any one record, like the admin sidebar. Rules
# name what they show and alias to auditor? or admin?:
#
#   alias_rule :view_admin_sidebar?, to: :auditor?
#
# and are asked as `allowed_to?(:view_admin_sidebar?, :staff)`.
class StaffPolicy < ApplicationPolicy
  # Admin-only items in the org, user and settings navs.
  alias_rule :view_admin_dock_items?, to: :auditor?
  # Rows in admin tables open in popovers.
  alias_rule :open_admin_popovers?, to: :admin?

end
