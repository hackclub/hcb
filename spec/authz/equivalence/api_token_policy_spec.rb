# frozen_string_literal: true

require "rails_helper"

RSpec.describe ApiTokenPolicy, type: :policy do
  authz_equivalence { { "a token" => ApiToken.new } }
end
