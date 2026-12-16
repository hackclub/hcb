# frozen_string_literal: true

require "rails_helper"

RSpec.describe ContractPolicy, type: :policy do
  authz_equivalence { { "a contract" => Contract.new } }
end
