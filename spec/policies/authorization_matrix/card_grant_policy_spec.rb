# frozen_string_literal: true

require "rails_helper"

# A card grant is checked against its org and against who sent it.
RSpec.describe Authz::CardGrantPolicy, type: :policy do
  with_card_grants = -> { authz_org(plan_type: Event::Plan::Internal) }
  managers = %i[manager parent_manager]

  describe "create? when the viewer is the sender" do
    rule_matrix :create?, record: ->(event, user) { build(:card_grant, event:, sent_by: user) }, org: with_card_grants,
                          web: managers + %i[admin],
                          v4: managers
  end

  describe "create? when the sender isn't a manager of the org" do
    rule_matrix :create?, record: ->(event) { build(:card_grant, event:, sent_by: create(:user)) }, org: with_card_grants,
                          web: [], v4: []
  end

  describe "create? when the sender is only a member of the org" do
    rule_matrix :create?, record: ->(event) { build(:card_grant, event:, sent_by: authz_position_user(event, :member)) }, org: with_card_grants,
                          web: [], v4: []
  end

  describe "create? when the sender is an auditor" do
    rule_matrix :create?, record: ->(event) { build(:card_grant, event:, sent_by: create(:user, :make_auditor)) }, org: with_card_grants,
                          web: [], v4: []
  end

  describe "create? when the sender manages a sub-organization only" do
    rule_matrix :create?, record: ->(event) { build(:card_grant, event:, sent_by: authz_position_user(create(:event, parent: event), :manager)) }, org: with_card_grants,
                          web: [], v4: []
  end

  {
    "another manager of the org"  => ->(event) { authz_position_user(event, :manager) },
    "a manager of the parent org" => ->(event) { authz_position_user(event.parent, :manager) },
    "an admin outside the org"    => ->(_event) { create(:user, :make_admin) },
  }.each do |sender, build_sender|
    describe "create? when the sender is #{sender}" do
      rule_matrix :create?, record: ->(event) { build(:card_grant, event:, sent_by: instance_exec(event, &build_sender)) }, org: with_card_grants,
                            web: managers + %i[admin], v4: managers
    end
  end

  describe "create? before a sender is set (the new grant form)" do
    rule_matrix :create?, record: ->(event) { build(:card_grant, event:, sent_by: nil) }, org: with_card_grants,
                          web: managers + %i[admin], v4: managers
  end

  describe "create? on a plan without card grants" do
    rule_matrix :create?, record: ->(event, user) { build(:card_grant, event:, sent_by: user) },
                          org: -> { authz_org(plan_type: Event::Plan::Standard) },
                          web: [], v4: []
  end

  # Issuing grants moves money: admin:write in v4, and admin:read isn't enough.
  # The viewer's "pretend not to be admin" is ignored in v4, but the sender is
  # asked as a plain user, so a pretending admin can't be their own sender.
  describe "create? with an admin:write token" do
    rule_matrix :create?, record: ->(event, user) { build(:card_grant, event:, sent_by: user) }, org: with_card_grants,
                          v4_scopes: "read write admin:write",
                          v4: managers + %i[admin]
  end

  describe "create? with an admin:read token" do
    rule_matrix :create?, record: ->(event, user) { build(:card_grant, event:, sent_by: user) }, org: with_card_grants,
                          v4_scopes: "read write admin:read",
                          v4: managers
  end
end
