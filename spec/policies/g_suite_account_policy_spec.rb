# frozen_string_literal: true

require "rails_helper"

RSpec.describe Authz::GSuiteAccountPolicy, type: :policy do
  # unmanage? is behind a per-user feature flag. The equivalence spec only
  # asks with the flag on, so these pin both states.
  describe "#unmanage?" do
    account = ->(event) { create(:g_suite_account, g_suite: create(:g_suite, event:)) }
    flagged = ->(event, user) do
      Flipper.enable_actor(:unmanage_gsuite_account, user) if user
      create(:g_suite_account, g_suite: create(:g_suite, event:))
    end

    context "without the unmanage_gsuite_account flag" do
      rule_matrix :unmanage?, record: account, web: []
    end

    context "without the flag, with an admin:write token" do
      rule_matrix :unmanage?, record: account, v4_scopes: "read write admin:write", v4: []
    end

    context "with the flag" do
      rule_matrix :unmanage?, record: flagged, web: %i[admin], v4: []
    end

    context "with the flag and an admin:write token" do
      rule_matrix :unmanage?, record: flagged, v4_scopes: "read write admin:write", v4: %i[admin admin_pretending]
    end

    context "with the flag and an admin:read token" do
      rule_matrix :unmanage?, record: flagged, v4_scopes: "read write admin:read", v4: []
    end
  end
end
