# frozen_string_literal: true

require "rails_helper"

RSpec.describe Column::AccountNumberPolicy, type: :policy do
  authz_equivalence(org: {
                      "live"               => -> { authz_org },
                      "demo"               => -> { authz_org(:demo_mode) },
                      "no account numbers" => -> { authz_org(plan_type: Event::Plan::SpendOnly) },
                    }) { |event| { "an account number" => Column::AccountNumber.new(event:) } }
end
