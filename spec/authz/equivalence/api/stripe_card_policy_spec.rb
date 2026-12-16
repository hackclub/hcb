# frozen_string_literal: true

require "rails_helper"

RSpec.describe Api::StripeCardPolicy, type: :policy do
  authz_equivalence(org: { "private" => -> { authz_org }, "transparent" => -> { authz_org(transparent: true) } }) do |event|
    { "on the org" => StripeCard.new(event:) }
  end
end
