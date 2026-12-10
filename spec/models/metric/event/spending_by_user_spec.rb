# frozen_string_literal: true

require "rails_helper"

RSpec.describe Metric::Event::SpendingByUser do
  let(:event) { create(:event) }
  let(:user) { create(:user) }

  def ledger_item(**attributes)
    create_ledger_item(ledger: event.ledger, **attributes)
  end

  it "adds up card charges and ACH transfers as positive cents" do
    ledger_item(amount_cents: 100_000, type: "Donation")
    ledger_item(amount_cents: -1_500, type: "CardCharge", author: user)
    ledger_item(amount_cents: -20_000, type: "AchTransfer", author: user)

    expect(described_class.new(subject: event).calculate).to eq(user.id => 21_500.0)
  end

  # Moving money to another HCB organization isn't spending it.
  it "leaves out transfers to other organizations" do
    ledger_item(amount_cents: -1_500, type: "CardCharge", author: user)
    ledger_item(amount_cents: -2_824_100, type: "Disbursement::Outgoing", author: user)

    expect(described_class.new(subject: event).calculate).to eq(user.id => 1_500.0)
  end

  it "leaves out charges that were declined and transfers that were rejected" do
    ledger_item(amount_cents: -1_500, type: "CardCharge", author: user)
    ledger_item(amount_cents: -9_000, type: "CardCharge", author: user, status: "declined")
    ledger_item(amount_cents: -5_000, type: "AchTransfer", author: user, status: "rejected")

    expect(described_class.new(subject: event).calculate).to eq(user.id => 1_500.0)
  end

  it "only counts this year" do
    ledger_item(amount_cents: -1_500, type: "CardCharge", author: user)
    ledger_item(amount_cents: -9_000, type: "CardCharge", author: user, datetime: Time.utc(Metric.year - 1, 12, 31, 23))

    expect(described_class.new(subject: event).calculate).to eq(user.id => 1_500.0)
  end
end
