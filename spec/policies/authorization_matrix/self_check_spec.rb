# frozen_string_literal: true

require "rails_helper"

# rule_matrix asks Authz policies and Pundit facades in different ways. One
# table, run against both, keeps the two branches honest.
module Authz
  class MatrixSelfCheckPolicy < Authz::ApplicationPolicy
    alias_rule :peek?, to: :show?

    def show? = staff?(:read) || reader?
    def destroy? = staff?(:write)

    private

    def membership_event = record

  end
end

MatrixSelfCheckPolicy = Authz::PunditFacade.for(Authz::MatrixSelfCheckPolicy)

[Authz::MatrixSelfCheckPolicy, MatrixSelfCheckPolicy].each do |policy|
  RSpec.describe policy, type: :policy do
    org_members = %i[reader member manager parent_reader parent_member parent_manager]
    staff = %i[auditor admin admin_pretending]

    rule_matrix :show?, record: ->(event) { event },
                        web: org_members + %i[auditor admin],
                        v4: org_members

    describe "peek? (an alias of show?)" do
      rule_matrix :peek?, record: ->(event) { event },
                          web: org_members + %i[auditor admin],
                          v4: org_members
    end

    describe "destroy?" do
      rule_matrix :destroy?, record: ->(event) { event }, web: %i[admin], v4: []
    end

    describe "with an admin:read token" do
      { show?: staff, destroy?: [] }.each do |rule, allowed|
        describe rule.to_s do
          rule_matrix rule, record: ->(event) { event }, personas: staff, v4: allowed, v4_scopes: "read admin:read"
        end
      end
    end

    describe "with an admin:write token" do
      # admin:write doesn't include admin:read: an auditor gets nothing from it.
      %i[show? destroy?].each do |rule|
        describe rule.to_s do
          rule_matrix rule, record: ->(event) { event }, personas: staff, v4: %i[admin admin_pretending], v4_scopes: "read admin:write"
        end
      end
    end

    describe "with an admin token for the controller's resource" do
      rule_matrix :show?, record: ->(event) { event },
                          v4_scopes: "read admin:comments:read", v4_resource: :comments,
                          v4: org_members + %i[auditor admin admin_pretending]
    end

    describe "with an admin token for another resource" do
      rule_matrix :show?, record: ->(event) { event },
                          v4_scopes: "read admin:comments:read", v4_resource: :cards,
                          v4: org_members
    end

    describe "with an admin token for a resource, on a controller with no resource" do
      rule_matrix :show?, record: ->(event) { event }, personas: staff,
                          v4_scopes: "read admin:comments:read", v4: []
    end

    # The Pundit facade gets index? from ApplicationPolicy, so this is for Authz only.
    describe "a rule the policy doesn't have", if: policy < ActionPolicy::Base do
      it "raises instead of denying" do
        expect { authz_rule_result(:index?, create(:event), create(:user), surface: :web) }
          .to raise_error(ActionPolicy::UnknownRule)
      end
    end
  end
end
