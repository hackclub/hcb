# frozen_string_literal: true

require "rails_helper"

RSpec.describe Api::ReimbursedExpensePolicy, type: :policy do
  authz_equivalence(org: { "private" => -> { authz_org }, "transparent" => -> { authz_org(transparent: true) } }) do |event|
    { "on the org" => Reimbursement::ExpensePayout.new(event:) }
  end
end
