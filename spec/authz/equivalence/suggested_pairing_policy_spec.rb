# frozen_string_literal: true

require "rails_helper"

RSpec.describe SuggestedPairingPolicy, type: :policy do
  authz_equivalence do |_event, user|
    pairing = ->(owner, receiptable = nil) { SuggestedPairing.new(receipt: Receipt.new(user: owner, receiptable:)) }
    records = { "someone else's unpaired receipt" => pairing.call(create(:user)) }
    if user
      records["the persona's unpaired receipt"] = pairing.call(user)
      records["the persona's paired receipt"] = pairing.call(user, Reimbursement::Expense.new)
    end
    records
  end
end
