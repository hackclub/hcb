# frozen_string_literal: true

require "rails_helper"

RSpec.describe BankAccountPolicy, type: :policy do
  authz_equivalence { { "a bank account" => BankAccount.new } }
end
