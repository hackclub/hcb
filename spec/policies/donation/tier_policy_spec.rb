# frozen_string_literal: true

require "rails_helper"

RSpec.describe Donation::TierPolicy, type: :policy do
  # The rules are the org's update?, whoever asks and wherever.
  rule_matrix :update?,
              record: ->(event) { Donation::Tier.new(event:) },
              web: %i[manager parent_manager admin],
              v4: %i[manager parent_manager]

  rule_matrix :update?,
              record: ->(event) { Donation::Tier.new(event:) },
              v4: %i[manager parent_manager admin admin_pretending],
              v4_scopes: "read write admin:write"

  # Without an org there are no managers to ask, so the rules are staff's alone.
  rule_matrix :update?,
              record: ->(_event) { Donation::Tier.new },
              web: %i[admin],
              v4: []

  rule_matrix :update?,
              record: ->(_event) { Donation::Tier.new },
              v4: %i[admin admin_pretending],
              v4_scopes: "read write admin:write"
end
