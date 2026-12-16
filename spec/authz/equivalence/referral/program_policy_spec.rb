# frozen_string_literal: true

require "rails_helper"

RSpec.describe Referral::ProgramPolicy, type: :policy do
  authz_equivalence { { "a program" => Referral::Program.new } }
end
