# frozen_string_literal: true

require "rails_helper"

RSpec.describe Employee::PaymentPolicy, type: :policy do
  authz_equivalence do |event, user|
    records = { "to someone else" => Employee::Payment.new(employee: Employee.new(event:, entity: create(:user))) }
    records["to the persona"] = Employee::Payment.new(employee: Employee.new(event:, entity: user)) if user
    records
  end
end
