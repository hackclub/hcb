# frozen_string_literal: true

require "rails_helper"

RSpec.describe Employee::PaymentPolicy, type: :policy do
  # Nothing about an employee payment is public.
  authz_equivalence(
    org: { "private" => -> { authz_org }, "transparent" => -> { authz_org(transparent: true) } },
    asks: { "to the persona" => %i[new? create? stub?] },
  ) do |event, user|
    records = { "to someone else" => Employee::Payment.new(employee: Employee.new(event:, entity: create(:user))) }
    records["to the persona"] = Employee::Payment.new(employee: Employee.new(event:, entity: user)) if user
    records
  end
end
