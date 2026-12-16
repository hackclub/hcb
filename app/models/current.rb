# frozen_string_literal: true

class Current < ActiveSupport::CurrentAttributes
  attribute :session

  # By default, this attribute has an unpersisted Governance::RequestContext.
  # Controllers/models can choose to save it to the database as needed.
  attribute :governance_request_context
  attribute :request_ip # Used by Doorkeeper to capture IP on token creation

  # Managed by FirstController but used across many layouts and partials
  # to render HCB's structure even when signed out / unverified
  attribute :unverified_user

  # Cache for Authz::Membership.role_at_least?, reset with each request and job
  attribute :role_at_least_cache

  # Authz::AdminShortcut's shadow mode: the policy rule being compared, and
  # the call sites already reported in this request or job
  attribute :admin_shortcut_rule, :admin_shortcut_reported

  def user
    session&.user
  end

end
