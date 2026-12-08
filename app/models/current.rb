# frozen_string_literal: true

class Current < ActiveSupport::CurrentAttributes
  attribute :session

  # By default, this attribute lazily builds an unpersisted Governance::RequestContext
  # on first read. Controllers/models can choose to save it to the database as needed.
  attribute :governance_request_context, :governance_request_context_builder
  attribute :request_ip # Used by Doorkeeper to capture IP on token creation

  # Managed by FirstController but used across many layouts and partials
  # to render HCB's structure even when signed out / unverified
  attribute :unverified_user

  def governance_request_context
    super || begin
      builder = governance_request_context_builder
      self.governance_request_context = builder.call if builder
    end
  end

  def governance_request_context=(value)
    self.governance_request_context_builder = nil
    super
  end

  def user
    session&.user
  end

end
