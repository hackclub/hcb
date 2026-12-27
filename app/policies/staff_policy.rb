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

  # With the admin redesign: the admin sidebar on admin pages outside the admin
  # namespace, and admin pins in the user sidebar.
  alias_rule :view_admin_sidebar?, :view_admin_pins?, to: :auditor?
  # Without it: the admin tools frame on the home page, and the page it loads.
  alias_rule :view_home_admin_tools?, to: :auditor?
  # The command bar's admin mode and its Airtable links.
  alias_rule :use_admin_commands?, to: :auditor?
  # Everyone's activity, not only the viewer's: the feed's toggle and
  # `scope=everyone`, and the activity page's full-width staff layout.
  alias_rule :view_everyones_activity?, to: :auditor?
  # "Show in ledger" on a transaction, and the `locate` param it links to.
  alias_rule :locate_ledger_items?, to: :auditor?
  # "ID: n" badges on combobox options.
  alias_rule :view_record_ids?, to: :admin?
  # Pages behind `signed_in_admin`, like the admin namespace. An org URL that
  # matches nothing sends these viewers to the admin org search, not home.
  alias_rule :open_admin_pages?, to: :auditor?
  # Finding the org behind a Stripe charge ID, on the bookkeeping page in the
  # admin namespace.
  alias_rule :look_up_stripe_charges?, to: :auditor?
  # Org URLs with the org's database ID (`/123`), not only its slug.
  alias_rule :look_up_organizations_by_id?, to: :auditor?
  # Rack::MiniProfiler on every page.
  alias_rule :use_mini_profiler?, to: :auditor?
  # The footer's SQL query counts and Rails and Ruby versions in production.
  alias_rule :view_page_load_stats?, to: :auditor?
  # /console, where audits1984 lists console sessions to audit.
  alias_rule :audit_console_sessions?, to: :auditor?
  # Turning any feature flag on or off for a user or org, not only the betas
  # FeaturesController lists.
  alias_rule :toggle_any_feature_flag?, to: :admin?
  # Logins made by impersonating someone, in activity feeds.
  alias_rule :view_impersonated_logins?, to: :auditor?
  # Rows in admin tables open in popovers.
  alias_rule :open_admin_popovers?, to: :admin?
  # The search API (SearchService::Engine) across every org, user, card,
  # transaction and report, not only the viewer's orgs.
  alias_rule :search_everything?, to: :auditor?
  # Sidekiq, maintenance tasks, Flipper and PgHero (AdminConstraint).
  alias_rule :open_admin_engines?, to: :admin?
  # /console, Blazer and /schema (AuditorConstraint).
  alias_rule :open_auditor_engines?, to: :auditor?
  # Doorkeeper's pages for registering and editing OAuth applications.
  alias_rule :manage_oauth_applications?, to: :admin?

end
