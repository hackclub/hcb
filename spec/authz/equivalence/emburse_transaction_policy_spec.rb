# frozen_string_literal: true

require "rails_helper"

RSpec.describe EmburseTransactionPolicy, type: :policy do
  authz_equivalence do |event|
    {
      "on the org"                  => EmburseTransaction.new(event:),
      "on another org, transparent" => EmburseTransaction.new(event: create(:event, is_public: true)),
      "on no org"                   => EmburseTransaction.new,
    }
  end
end
