# frozen_string_literal: true

require "rails_helper"

RSpec.describe GSuite::RevocationPolicy, type: :policy do
  authz_equivalence { { "a revocation" => GSuite::Revocation.new } }
end
