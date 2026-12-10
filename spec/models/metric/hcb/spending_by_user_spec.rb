# frozen_string_literal: true

require "rails_helper"

RSpec.describe Metric::Hcb::SpendingByUser do
  let(:card_spender) { create(:user) }
  let(:transferrer) { create(:user) }

  # The ranking only reads ledger items, so insert them directly instead of
  # going through each transaction type's balance checks and Stripe lookups.
  def item(author, cents, type, status: "settled")
    row = {
      author_id: author.id, amount_cents: -cents, linked_object_type: type, status:,
      datetime: Time.current, memo: type, created_at: Time.current, updated_at: Time.current
    }
    Ledger::Item.insert!(row)
  end

  def ranking = described_class.new.calculate

  it "adds up each user's spending the same way as their \"you spent\" total" do
    item(card_spender, 10_000, "CardCharge")
    item(transferrer, 2_500, "AchTransfer")
    item(transferrer, 300, "Check")
    item(transferrer, 200, "IncreaseCheck")

    expect(ranking).to eq(card_spender.id => 10_000, transferrer.id => 3_000)
    [card_spender, transferrer].each do |user|
      expect(ranking[user.id]).to eq(Metric::User::TotalSpent.new(subject: user).calculate)
    end
  end

  it "ranks the biggest spender first" do
    item(card_spender, 10_000, "CardCharge")
    item(transferrer, 20_000, "AchTransfer")

    expect(ranking.keys).to eq([transferrer.id, card_spender.id])
  end

  it "doesn't count disbursements, which move money between organizations" do
    item(card_spender, 10_000, "CardCharge")
    item(transferrer, 500, "AchTransfer")
    item(transferrer, 1_000_000, "Disbursement")

    expect(ranking.keys).to eq([card_spender.id, transferrer.id])
    expect(ranking[transferrer.id]).to eq(500)
  end

  it "doesn't count transfers that were rejected" do
    item(transferrer, 500, "AchTransfer")
    item(transferrer, 9_000, "AchTransfer", status: "rejected")

    expect(ranking[transferrer.id]).to eq(500)
  end

  it "leaves out people with no spending" do
    item(card_spender, 1_000, "CardCharge")
    item(card_spender, -1_000, "CardCharge")

    expect(ranking).not_to have_key(card_spender.id)
  end

  it "leaves out the system user" do
    system_user = create(:user, id: User::SYSTEM_USER_ID)
    item(system_user, 500, "AchTransfer")

    expect(ranking).not_to have_key(system_user.id)
  end
end
