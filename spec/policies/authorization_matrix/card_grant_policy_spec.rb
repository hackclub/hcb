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
end
