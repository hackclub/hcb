# frozen_string_literal: true

require "rails_helper"

# Who may do what with a wire, on the web and in v4. Staff need the matching
# admin scope in v4; "pretend not to be admin" only counts on the web.
RSpec.describe WirePolicy, type: :policy do
  wire = ->(event) { Wire.new(event:) }
  on_the_org = %i[reader member manager parent_reader parent_member parent_manager]
  managers = %i[manager parent_manager]

  describe "new?" do
    rule_matrix :new?, record: wire, web: on_the_org + %i[auditor admin], v4: on_the_org
  end

  describe "create?" do
    rule_matrix :create?, record: wire, web: managers + %i[admin], v4: managers
  end

  describe "create? with an admin:write token" do
    rule_matrix :create?, record: wire, v4_scopes: "read write admin:write", v4: managers + %i[admin admin_pretending]
  end

  describe "create? with an admin:read token" do
    rule_matrix :create?, record: wire, v4_scopes: "read write admin:read", v4: managers
  end

  describe "create? on a demo org" do
    rule_matrix :create?, record: wire, org: -> { authz_org(:demo_mode) }, web: [], v4: []
  end

  describe "send_wire?" do
    rule_matrix :send_wire?, record: wire, web: %i[admin], v4: []
  end

  describe "send_wire? with an admin:read token" do
    rule_matrix :send_wire?, record: wire, v4_scopes: "read write admin:read", v4: []
  end

  describe "send_wire? with an admin:write token" do
    rule_matrix :send_wire?, record: wire, v4_scopes: "read write admin:write", v4: %i[admin admin_pretending]
  end

  describe "reject?" do
    rule_matrix :reject?, record: wire, web: managers + %i[admin], v4: managers
  end

  describe "reject? once approved" do
    rule_matrix :reject?, record: ->(event) { Wire.new(event:, aasm_state: "approved") }, web: %i[admin], v4: []
  end

  describe "update?" do
    rule_matrix :update?, record: wire, web: %i[admin], v4: []
  end

  describe "update? once approved" do
    rule_matrix :update?, record: ->(event) { Wire.new(event:, aasm_state: "approved") }, personas: %i[admin], web: [], v4: []
  end

  describe "track?" do
    payout = ->(event, reporter) { Wire.new(event:).tap { it.association(:reimbursement_payout_holding).target = Reimbursement::PayoutHolding.new(report: Reimbursement::Report.new(user: reporter)) } }

    describe "a wire the persona sent" do
      rule_matrix :track?, record: ->(event, user) { Wire.new(event:, user:) }, web: %i[auditor admin], v4: []
    end

    describe "a wire paying out the persona's report" do
      rule_matrix :track?, record: ->(event, user) { payout.call(event, user) },
                           web: AuthorizationMatrix::PERSONAS - %i[signed_out], v4: AuthorizationMatrix::PERSONAS - %i[signed_out]
    end

    describe "a wire paying out someone else's report" do
      rule_matrix :track?, record: ->(event, _user) { payout.call(event, create(:user)) },
                           personas: %i[reader manager auditor], web: %i[auditor], v4: []
    end
  end
end
