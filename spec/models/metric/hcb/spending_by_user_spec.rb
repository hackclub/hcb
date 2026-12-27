# frozen_string_literal: true

require "rails_helper"

RSpec.describe Metric::Hcb::SpendingByUser do
  let_it_be(:card_spender) { create(:user) }
  let_it_be(:transferrer) { create(:user) }

  # The ranking is plain SQL over these tables, so insert the rows directly
  # instead of going through each model's balance checks and Stripe lookups.
  let_it_be(:event) { create(:event) }
  let(:ledger) { event.ledger || Ledger.create!(event:, primary: true) }

  def card_spend(user, cents)
    cardholder = create(:stripe_cardholder, user:)
    row = {
      amount_cents: -cents, date_posted: Date.current, unique_bank_identifier: "STRIPEISSUING1",
      stripe_transaction: { "cardholder" => cardholder.stripe_id }
    }
    RawStripeTransaction.insert!(row)
  end

  def ach_transfer(user, amount, **attributes)
    AchTransfer.insert!({ creator_id: user.id, amount:, event_id: event.id, ledger_id: ledger.id, aasm_state: "deposited", **attributes })
  end

  def disbursement(user, amount)
    row = {
      requested_by_id: user.id, amount:, name: "Transfer", event_id: event.id, source_event_id: event.id,
      source_ledger_id: ledger.id, destination_ledger_id: ledger.id, aasm_state: "deposited", transfer_type: "transfer"
    }
    Disbursement.insert!(row)
  end

  def check(user, amount, **attributes)
    Check.insert!({ creator_id: user.id, amount:, aasm_state: "deposited", **attributes })
  end

  def increase_check(user, amount, **attributes)
    row = {
      user_id: user.id, amount:, event_id: event.id, ledger_id: ledger.id, aasm_state: "approved",
      increase_status: "deposited", approved_at: Time.current, **attributes
    }
    IncreaseCheck.insert!(row)
  end

  def ranking = described_class.new.calculate

  it "adds up each user's spending the same way as their \"you spent\" total" do
    card_spend(card_spender, 10_000)
    ach_transfer(transferrer, 2_500)
    ach_transfer(transferrer, 500)

    expect(ranking).to eq(card_spender.id => 10_000, transferrer.id => 3_000)
    [card_spender, transferrer].each do |user|
      expect(ranking[user.id]).to eq(Metric::User::TotalSpent.new(subject: user).calculate)
    end
  end

  it "ranks the biggest spender first" do
    card_spend(card_spender, 10_000)
    ach_transfer(transferrer, 20_000)

    expect(ranking.keys).to eq([transferrer.id, card_spender.id])
  end

  it "doesn't count disbursements, which move money between organizations" do
    card_spend(card_spender, 10_000)
    ach_transfer(transferrer, 500)
    disbursement(transferrer, 1_000_000)

    expect(ranking.keys).to eq([card_spender.id, transferrer.id])
    expect(ranking[transferrer.id]).to eq(500)
  end

  it "doesn't count rejected ACH transfers" do
    ach_transfer(transferrer, 500)
    ach_transfer(transferrer, 9_000, rejected_at: Time.current)

    expect(ranking[transferrer.id]).to eq(500)
  end

  it "only counts checks that weren't rejected and Increase checks that were approved and deposited" do
    check(transferrer, 400)
    check(transferrer, 9_000, rejected_at: Time.current)
    increase_check(transferrer, 600)
    increase_check(transferrer, 9_000, increase_status: "pending")
    increase_check(transferrer, 9_000, approved_at: nil)

    expect(ranking[transferrer.id]).to eq(1_000)
    expect(ranking[transferrer.id]).to eq(Metric::User::TotalSpent.new(subject: transferrer).calculate)
  end

  it "leaves out the system user" do
    system_user = create(:user, id: User::SYSTEM_USER_ID)
    ach_transfer(system_user, 500)

    expect(ranking).not_to have_key(system_user.id)
  end
end
