# frozen_string_literal: true

require "rails_helper"

# A card grant is checked against its org and against who sent it.
RSpec.describe CardGrantPolicy, type: :policy do
  with_card_grants = -> { authz_org(plan_type: Event::Plan::Internal) }

  describe "create? when the viewer is the sender" do
    rule_matrix :create?, record: ->(event, user) { build(:card_grant, event:, sent_by: user) }, org: with_card_grants,
                          web: %i[manager parent_manager admin],
                          v4: %i[manager parent_manager]
  end

  describe "create? when the sender isn't a manager of the org" do
    rule_matrix :create?, record: ->(event) { build(:card_grant, event:, sent_by: create(:user)) }, org: with_card_grants,
                          web: [], v4: []
  end

  describe "create? when the sender is only a member of the org" do
    rule_matrix :create?, record: ->(event) { build(:card_grant, event:, sent_by: authz_position_user(event, :member)) }, org: with_card_grants,
                          web: [], v4: []
  end

  describe "create? when the sender is an admin outside the org" do
    rule_matrix :create?, record: ->(event) { build(:card_grant, event:, sent_by: create(:user, :make_admin)) }, org: with_card_grants,
                          web: %i[manager parent_manager admin],
                          v4: %i[manager parent_manager]
  end

  describe "create? on a plan without card grants" do
    rule_matrix :create?, record: ->(event, user) { build(:card_grant, event:, sent_by: user) },
                          org: -> { authz_org(plan_type: Event::Plan::Standard) },
                          web: [], v4: []
  end

  # Issuing grants moves money: admin:write in v4, and admin:read isn't enough.
  describe "create? with an admin:write token" do
    rule_matrix :create?, record: ->(event, user) { build(:card_grant, event:, sent_by: user) }, org: with_card_grants,
                          v4_scopes: "read write admin:write",
                          v4: %i[manager parent_manager admin]
  end

  describe "create? with an admin:read token" do
    rule_matrix :create?, record: ->(event, user) { build(:card_grant, event:, sent_by: user) }, org: with_card_grants,
                          v4_scopes: "read write admin:read",
                          v4: %i[manager parent_manager]
  end
end
