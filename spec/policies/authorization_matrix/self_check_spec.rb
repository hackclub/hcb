# frozen_string_literal: true

require "rails_helper"

# rule_matrix asks Authz policies and Pundit facades in different ways. One
# table, run against both, keeps the two branches honest.
module Authz
  class MatrixSelfCheckPolicy < Authz::ApplicationPolicy
    def show? = staff?(:read) || reader?

    private

    def membership_event = record

  end
end

MatrixSelfCheckPolicy = Authz::PunditFacade.for(Authz::MatrixSelfCheckPolicy)

[Authz::MatrixSelfCheckPolicy, MatrixSelfCheckPolicy].each do |policy|
  RSpec.describe policy, type: :policy do
    org_members = %i[reader member manager parent_reader parent_member parent_manager]

    rule_matrix :show?, record: ->(event) { event },
                        web: org_members + %i[auditor admin],
                        v4: org_members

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
  end
end
