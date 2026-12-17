# frozen_string_literal: true

require "rails_helper"

# Who may do what with a PayPal transfer.
RSpec.describe Authz::PaypalTransferPolicy, type: :policy do
  transfer = ->(event) { PaypalTransfer.new(event:) }
  managers = %i[manager parent_manager]

  describe "reject?" do
    rule_matrix :reject?, record: transfer, web: managers + %i[admin], v4: managers
  end

  describe "reject? on a demo org" do
    rule_matrix :reject?, record: transfer, org: -> { authz_org(:demo_mode) }, web: [], v4: []
  end

  describe "reject? a transfer the persona sent" do
    rule_matrix :reject?, record: ->(event, user) { PaypalTransfer.new(event:, user:) },
                          personas: %i[outsider reader member], web: [], v4: []
  end

  %i[approve? mark_failed?].each do |rule|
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
end
