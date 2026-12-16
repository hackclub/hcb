# frozen_string_literal: true

require "rails_helper"

RSpec.describe FeePolicy, type: :policy do
  authz_equivalence { { "a fee" => Fee.new } }
end
