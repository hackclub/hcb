# frozen_string_literal: true

require "rails_helper"

# Spending controls cap what a member can spend, and an allowance raises the
# cap, so who may set either decides who can move money on a card.
RSpec.describe Authz::OrganizerPosition::Spending::ControlPolicy, type: :policy do
  control_on = ->(role) { ->(event) { OrganizerPosition::Spending::Control.new(organizer_position: create(:organizer_position, event:, role:)) } }
  managers = %i[manager parent_manager]

  describe "index? on a member's control" do
    rule_matrix :index?, record: control_on.call(:member),
                         web: managers + %i[auditor admin],
                         v4: managers
  end

  describe "index? on the viewer's own control" do
    rule_matrix :index?, record: ->(event, user) { OrganizerPosition::Spending::Control.new(organizer_position: OrganizerPosition.find_by!(event:, user:)) },
                         personas: %i[reader member manager],
                         web: %i[reader member manager],
                         v4: %i[reader member manager]
  end

  describe "create? on a member" do
    rule_matrix :create?, record: control_on.call(:member),
                          web: managers + %i[admin],
                          v4: managers
  end

  describe "create? on a reader" do
    rule_matrix :create?, record: control_on.call(:reader),
                          web: managers + %i[admin],
                          v4: managers
  end

  # Managers can't be capped by other managers, only by HCB staff.
  describe "create? on a manager" do
    rule_matrix :create?, record: control_on.call(:manager),
                          web: %i[admin],
                          v4: []
  end

  describe "new? on a member, as the controls page asks" do
    rule_matrix :new?, record: control_on.call(:member),
                       web: managers + %i[admin]
  end

  describe "destroy? on a member's control" do
    rule_matrix :destroy?, record: control_on.call(:member),
                           web: managers + %i[admin],
                           v4: managers
  end

  describe "destroy? on a manager's control" do
    rule_matrix :destroy?, record: control_on.call(:manager),
                           web: managers + %i[admin],
                           v4: managers
  end

  describe "a member can't lift their own control" do
    own = ->(event, user) { OrganizerPosition::Spending::Control.new(organizer_position: OrganizerPosition.find_by!(event:, user:)) }

    describe "destroy?" do
      rule_matrix :destroy?, record: own, personas: %i[reader member], web: [], v4: []
    end
    describe "create?" do
      rule_matrix :create?, record: own, personas: %i[reader member], web: [], v4: []
    end
  end

  # v4 needs the matching admin scope, and ignores "pretend not to be admin".
  describe "with an admin:read token" do
    describe "index?" do
      rule_matrix :index?, record: control_on.call(:member), v4_scopes: "read write admin:read",
                           v4: managers + %i[auditor admin admin_pretending]
    end
    describe "create?" do
      rule_matrix :create?, record: control_on.call(:member), v4_scopes: "read write admin:read",
                            v4: managers
    end
    describe "destroy?" do
      rule_matrix :destroy?, record: control_on.call(:member), v4_scopes: "read write admin:read",
                             v4: managers
    end
  end

  describe "with an admin:write token" do
    describe "create?" do
      rule_matrix :create?, record: control_on.call(:manager), v4_scopes: "read write admin:write",
                            v4: %i[admin admin_pretending]
    end
    describe "destroy?" do
      rule_matrix :destroy?, record: control_on.call(:member), v4_scopes: "read write admin:write",
                             v4: managers + %i[admin admin_pretending]
    end
    # index? asks staff for admin:read, but admins also pass manager?, which takes admin:write.
    describe "index?" do
      rule_matrix :index?, record: control_on.call(:member), v4_scopes: "read write admin:write",
                           v4: managers + %i[admin admin_pretending]
    end
  end

  # Signed out, nobody's control is "your own", even one whose position has no user.
  it "index? denies a signed-out visitor on a control whose position has no user" do
    control = OrganizerPosition::Spending::Control.new(organizer_position: OrganizerPosition.new(event: create(:event), role: :member))

    expect(described_class.new(control, user: nil).apply(:index?)).to be(false)
  end
end

RSpec.describe Authz::OrganizerPosition::Spending::Control::AllowancePolicy, type: :policy do
  managers = %i[manager parent_manager]
  # Built as OrganizerPosition::Spending::Control::AllowancesController#create builds it.
  allowance_on = lambda do |role|
    lambda do |event|
      control = OrganizerPosition::Spending::Control.create!(organizer_position: create(:organizer_position, event:, role:))
      control.allowances.build(authorized_by: create(:user), amount_cents: 500, memo: "Snacks")
    end
  end

  describe "create? on a member's control" do
    rule_matrix :create?, record: allowance_on.call(:member),
                          web: managers + %i[admin],
                          v4: managers
  end

  describe "new? on a member's control, as the controls page asks" do
    rule_matrix :new?, record: allowance_on.call(:member),
                       web: managers + %i[admin]
  end

  describe "a member can't raise their own allowance" do
    rule_matrix :create?, personas: %i[reader member], web: [], v4: [],
                          record: lambda { |event, user|
                            control = OrganizerPosition::Spending::Control.create!(organizer_position: OrganizerPosition.find_by!(event:, user:))
                            control.allowances.build(authorized_by: user, amount_cents: 500, memo: "For me")
                          }
  end

  describe "with an admin:read token" do
    rule_matrix :create?, record: allowance_on.call(:member), v4_scopes: "read write admin:read",
                          v4: managers
  end

  describe "with an admin:write token" do
    rule_matrix :create?, record: allowance_on.call(:member), v4_scopes: "read write admin:write",
                          v4: managers + %i[admin admin_pretending]
  end
end
