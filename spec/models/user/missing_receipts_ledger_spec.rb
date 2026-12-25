# frozen_string_literal: true

require "rails_helper"

RSpec.describe User, "#missing_receipts_ledger", type: :model do
  it "is opened with the user, as a non-primary ledger with no owner" do
    user = create(:user)

    ledger = user.reload.missing_receipts_ledger
    expect(ledger).to be_present
    expect(ledger).not_to be_primary
    expect(ledger.event).to be_nil
    expect(ledger.card_grant).to be_nil
    expect(ledger.items).to be_empty
  end

  it "is each user's own" do
    expect(create(:user).missing_receipts_ledger).not_to eq(create(:user).missing_receipts_ledger)
  end
end
