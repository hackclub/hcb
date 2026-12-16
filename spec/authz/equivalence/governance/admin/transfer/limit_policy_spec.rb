# frozen_string_literal: true

require "rails_helper"

RSpec.describe Governance::Admin::Transfer::LimitPolicy, type: :policy do
  # No persona is a superadmin, so the admins become one here.
  authz_equivalence do |_event, user|
    user.update_column(:access_level, User.access_levels[:superadmin]) if user&.admin?(override_pretend: true)
    { "a limit" => Governance::Admin::Transfer::Limit.new }
  end
end
