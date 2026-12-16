# frozen_string_literal: true

require "rails_helper"

RSpec.describe EmburseCardPolicy, type: :policy do
  authz_equivalence do |event|
    {
      "a card on the org"                  => EmburseCard.new(event:),
      "a card on another org, transparent" => EmburseCard.new(event: create(:event, is_public: true)),
    }
  end
end
