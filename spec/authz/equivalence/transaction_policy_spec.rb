# frozen_string_literal: true

require "rails_helper"

RSpec.describe TransactionPolicy, type: :policy do
  authz_equivalence do |event|
    {
      "on the org"                  => create(:fee_relationship, event:).t_transaction,
      # is_public no longer opens these (hackclub/hcb#675)
      "on another org, transparent" => create(:fee_relationship, event: create(:event, is_public: true)).t_transaction,
      "on no org"                   => create(:transaction),
    }
  end
end
