# frozen_string_literal: true

require "rails_helper"

RSpec.describe EventTagPolicy, type: :policy do
  authz_equivalence { { "a tag" => EventTag.new } }
end
