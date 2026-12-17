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
  # The orange admin tools boxes that `admin_tool` draws around staff UI.
  alias_rule :view_admin_tools?, to: :auditor?

  # `admin_tool(override_pretend: true)`: staff pretending not to be admin
  # still see it, so they can stop pretending.
  def view_admin_tools_while_pretending? = user.present? && user.auditor?(override_pretend: true)

end
