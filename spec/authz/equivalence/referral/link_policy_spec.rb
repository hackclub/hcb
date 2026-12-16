# frozen_string_literal: true

require "rails_helper"

RSpec.describe Referral::LinkPolicy, type: :policy do
  authz_equivalence(uncovered: { show?: "anyone may open a referral link" }) { { "a link" => Referral::Link.new } }
end
