# frozen_string_literal: true

require "rails_helper"

RSpec.describe StripeCard::PersonalizationDesignPolicy, type: :policy do
  authz_equivalence { { "a design" => StripeCard::PersonalizationDesign.new } }
end
