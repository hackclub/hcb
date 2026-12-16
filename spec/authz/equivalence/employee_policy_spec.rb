# frozen_string_literal: true

require "rails_helper"

RSpec.describe EmployeePolicy, type: :policy do
  authz_equivalence(org: {
                      "live"        => -> { authz_org },
                      "demo"        => -> { authz_org(:demo_mode) },
                      # Nothing about an employee is public.
                      "transparent" => -> { authz_org(transparent: true) },
                    }) do |event, user|
    other = create(:user)
    records = {
      "someone else, onboarding" => Employee.new(event:, entity: other),
      "someone else, onboarded"  => Employee.new(event:, entity: other, aasm_state: "onboarded"),
    }
    records["the persona"] = Employee.new(event:, entity: user) if user
    records
  end
end
