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
  # With the admin redesign: the admin sidebar on admin pages outside the admin
  # namespace, and admin pins in the user sidebar.
  alias_rule :view_admin_sidebar?, :view_admin_pins?, to: :auditor?
  # Without it: the admin tools frame on the home page.
  alias_rule :view_home_admin_tools?, to: :auditor?
  # The command bar's admin mode and its Airtable links.
  alias_rule :use_admin_commands?, to: :auditor?
  # Everyone's activity, not only the viewer's: the feed's toggle and
  # `scope=everyone`, and the activity page's full-width staff layout.
  alias_rule :view_everyones_activity?, to: :auditor?
  # "ID: n" badges on combobox options.
  alias_rule :view_record_ids?, to: :admin?

end
