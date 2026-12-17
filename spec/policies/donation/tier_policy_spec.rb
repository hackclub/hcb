# frozen_string_literal: true

require "rails_helper"

RSpec.describe Authz::Donation::TierPolicy, type: :policy do
  # The rules are the org's update?, whoever asks and wherever.
  context "on the org" do
    rule_matrix :update?,
                record: ->(event) { Donation::Tier.new(event:) },
                web: %i[manager parent_manager admin],
                v4: %i[manager parent_manager]
  end

  context "on the org, with admin scopes" do
    rule_matrix :update?,
                record: ->(event) { Donation::Tier.new(event:) },
                v4: %i[manager parent_manager admin admin_pretending],
                v4_scopes: "read write admin:write"
  end

  # Without an org there are no managers to ask, so the rules are staff's alone.
  context "without an org" do
    rule_matrix :update?,
                record: ->(_event) { Donation::Tier.new },
                web: %i[admin],
                v4: []
  end

  context "without an org, with admin scopes" do
    rule_matrix :update?,
                record: ->(_event) { Donation::Tier.new },
                v4: %i[admin admin_pretending],
                v4_scopes: "read write admin:write"
  end
end
