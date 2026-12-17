# frozen_string_literal: true

require "rails_helper"

# Who may do what with a check, on the web and in v4. Staff need the matching
# admin scope in v4; "pretend not to be admin" only counts on the web.
RSpec.describe Authz::IncreaseCheckPolicy, type: :policy do
  check = ->(event) { IncreaseCheck.new(event:) }
  issued = ->(event) { IncreaseCheck.new(event:, aasm_state: "approved", column_status: "issued") }
  on_the_org = %i[reader member manager parent_reader parent_member parent_manager]
  managers = %i[manager parent_manager]

  describe "new?" do
    rule_matrix :new?, record: check, web: on_the_org + %i[auditor admin], v4: on_the_org
  end

  %i[create? reject?].each do |rule|
    describe rule.to_s do
      rule_matrix rule, record: check, web: managers + %i[admin], v4: managers
    end

    describe "#{rule} with an admin:write token" do
      rule_matrix rule, record: check, v4_scopes: "read write admin:write", v4: managers + %i[admin admin_pretending]
    end

    describe "#{rule} with an admin:read token" do
      rule_matrix rule, record: check, v4_scopes: "read write admin:read", v4: managers
    end

    describe "#{rule} on a demo org" do
      rule_matrix rule, record: check, org: -> { authz_org(:demo_mode) }, web: [], v4: []
    end
  end

  describe "stop? an issued check" do
    rule_matrix :stop?, record: issued, web: managers + %i[admin], v4: managers
  end

  # No rule looks at who sent it.
  %i[create? reject? stop?].each do |rule|
    describe "#{rule} an issued check the persona sent" do
      rule_matrix rule, record: ->(event, user) { IncreaseCheck.new(event:, user:, aasm_state: "approved", column_status: "issued") },
                        personas: %i[outsider reader member], web: [], v4: []
    end
  end

  describe "stop? a check that isn't issued" do
    rule_matrix :stop?, record: check, personas: %i[manager admin], web: [], v4: []
  end

  describe "stop? on a demo org" do
    rule_matrix :stop?, record: issued, org: -> { authz_org(:demo_mode) }, web: [], v4: []
  end

  describe "approve?" do
    rule_matrix :approve?, record: check, web: %i[admin], v4: []
  end

  describe "approve? with an admin:read token" do
    rule_matrix :approve?, record: check, v4_scopes: "read write admin:read", v4: []
  end

  describe "approve? with an admin:write token" do
    rule_matrix :approve?, record: check, v4_scopes: "read write admin:write", v4: %i[admin admin_pretending]
  end
end
