# frozen_string_literal: true

require "rails_helper"

RSpec.describe EmburseCardPolicy, type: :policy do
  authz_equivalence { |event| { "a card on the org" => EmburseCard.new(event:) } }
end
