# frozen_string_literal: true

require "rails_helper"

# Who may do what with a Wise transfer.
RSpec.describe Authz::WiseTransferPolicy, type: :policy do
  transfer = ->(event) { WiseTransfer.new(event:) }
  on_the_org = %i[reader member manager parent_reader parent_member parent_manager]
  managers = %i[manager parent_manager]

  describe "new?" do
    rule_matrix :new?, record: transfer, web: on_the_org + %i[auditor admin], v4: on_the_org
  end

  describe "create?" do
    rule_matrix :create?, record: transfer, web: managers + %i[admin], v4: managers
  end

  describe "create? on a demo org" do
    rule_matrix :create?, record: transfer, org: -> { authz_org(:demo_mode) }, web: [], v4: []
  end

  %i[approve? reject? update? mark_sent? mark_failed?].each do |rule|
    describe rule.to_s do
      rule_matrix rule, record: transfer, web: %i[admin]
    end
  end

  describe "approve? with an admin:read token" do
    rule_matrix :approve?, record: transfer, v4_scopes: "read write admin:read", v4: []
  end

  describe "approve? with an admin:write token" do
    rule_matrix :approve?, record: transfer, v4_scopes: "read write admin:write", v4: %i[admin admin_pretending]
  end

  # Asked about a blank transfer: anyone on any org, and staff. An admin
  # pretending not to be one is on no org. Signed out, Pundit raised.
  describe "generate_quote?" do
    on_some_org = %i[outsider reader member manager parent_reader parent_member parent_manager child_manager]

    rule_matrix :generate_quote?, record: ->(_event) { WiseTransfer.new }, web: on_some_org + %i[auditor admin], v4: on_some_org
  end
end
