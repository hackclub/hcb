# frozen_string_literal: true

require "rails_helper"

RSpec.describe Employee::PaymentPolicy, type: :policy do
  describe "#review?" do
    context "when someone else is being paid" do
      rule_matrix :review?, record: ->(event) { Employee.new(event:, entity: create(:user)).payments.build },
                            web: %i[manager parent_manager admin]
    end

    context "when the reviewer is the one being paid" do
      rule_matrix :review?, record: ->(event, user) { Employee.new(event:, entity: user).payments.build },
                            web: [], personas: AuthorizationMatrix::PERSONAS - %i[signed_out]
    end
  end
end
