# frozen_string_literal: true

class Current < ActiveSupport::CurrentAttributes
  attribute :session

  # By default, this attribute has an unpersisted Governance::RequestContext.
  # Controllers/models can choose to save it to the database as needed.
  attribute :governance_request_context
  attribute :request_ip # Used by Doorkeeper to capture IP on token creation
  attribute :request_base_url # Used by Doorkeeper to check which server MCP clients ask for tokens for

  # How the current v5 API request arrived: :http or :mcp
  attribute :api_transport

  # Managed by FirstController but used across many layouts and partials
  # to render HCB's structure even when signed out / unverified
  attribute :unverified_user

  # Cache for Authz::Membership and ApiAuthorization#allowed_event_ids, reset with
  # each request and job
  attribute :role_at_least_cache

  # Cache for Authz::UserVisibility and Api::V5::TaskSummary
  attribute :user_visibility

  def user
    session&.user
  end

end
