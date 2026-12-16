# frozen_string_literal: true

require "rails_helper"

RSpec.describe OrganizerPosition::Spending::ControlPolicy, type: :policy do
  authz_equivalence do |event, user|
    control = ->(role, owner = create(:user)) { OrganizerPosition::Spending::Control.new(organizer_position: OrganizerPosition.new(event:, user: owner, role:)) }

    records = {
      "on a member"  => control.call(:member),
      "on a manager" => control.call(:manager),
    }
    if user
      own = OrganizerPosition.find_by(event:, user:) || OrganizerPosition.new(event:, user:, role: :member)
      records["on the persona"] = OrganizerPosition::Spending::Control.new(organizer_position: own)
    end
    records
  end
end
