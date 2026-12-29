# frozen_string_literal: true

require "rails_helper"

RSpec.describe GSuiteAliasPolicy, type: :policy do
  build_alias = ->(g_suite) { build(:g_suite_alias, g_suite_account: create(:g_suite_account, g_suite:)) }
  revocation = ->(event) { GSuite::Revocation.create!(g_suite: create(:g_suite, event:), reason: :invalid_dns) }

  %i[create? destroy?].each do |rule|
    context "#{rule} without a revocation" do
      rule_matrix rule, record: ->(event) { instance_exec(create(:g_suite, event:), &build_alias) },
                        web: %i[manager parent_manager admin],
                        v4: %i[manager parent_manager]
    end

    context "#{rule} with a pending revocation" do
      rule_matrix rule, record: ->(event) { instance_exec(instance_exec(event, &revocation).g_suite, &build_alias) },
                        web: %i[manager parent_manager admin],
                        v4: %i[manager parent_manager]
    end

    context "#{rule} once the Google Workspace is revoked" do
      rule_matrix rule, record: ->(event) { instance_exec(instance_exec(event, &revocation).tap(&:mark_revoked!).g_suite, &build_alias) },
                        web: %i[admin],
                        v4: []
    end
  end
end
