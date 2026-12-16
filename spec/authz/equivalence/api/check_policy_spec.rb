# frozen_string_literal: true

require "rails_helper"

RSpec.describe Api::CheckPolicy, type: :policy do
  authz_equivalence(org: { "private" => -> { authz_org }, "transparent" => -> { authz_org(transparent: true) } }) do |event|
    { "on the org" => Check.new.tap { it.association(:event).target = event } }
  end
end
