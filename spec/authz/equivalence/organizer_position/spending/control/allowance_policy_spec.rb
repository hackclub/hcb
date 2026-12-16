# frozen_string_literal: true

require "rails_helper"

RSpec.describe OrganizerPosition::Spending::Control::AllowancePolicy, type: :policy do
  authz_equivalence do |event|
    control = OrganizerPosition::Spending::Control.new(organizer_position: OrganizerPosition.new(event:, user: create(:user), role: :member))
    {
      "on a member's control" => OrganizerPosition::Spending::Control::Allowance.new(control:).tap { it.association(:event).target = event },
      # Without an org nobody holds a role, so only the staff check is left.
      "on no org"             => OrganizerPosition::Spending::Control::Allowance.new,
    }
  end
end
