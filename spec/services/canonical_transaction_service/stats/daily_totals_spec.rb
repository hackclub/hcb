# frozen_string_literal: true

require "rails_helper"

RSpec.describe CanonicalTransactionService::Stats::DailyTotals do
  def transaction(amount_cents, date:, event: create(:event))
    ct = create(:canonical_transaction, amount_cents:, date:)
    create(:canonical_event_mapping, canonical_transaction: ct, event:)
    ct
  end

  it "totals raised and spent (as a positive amount) for each day, oldest first" do
    today = Date.current
    event = create(:event)
    transaction(12_00, date: today, event:)
    transaction(-5_00, date: today, event:)
    transaction(3_00, date: today - 2.days, event:)
    transaction(7_00, date: today - 3.days, event:) # before the period

    totals = described_class.new(days: 3, today:).run

    expect(totals[:raised]).to eq([
                                    { date: (today - 2.days).iso8601, value: 3_00 },
                                    { date: (today - 1.day).iso8601, value: 0 },
                                    { date: today.iso8601, value: 12_00 }
                                  ])
    expect(totals[:spent].pluck(:value)).to eq([0, 0, 5_00])
  end

  it "leaves out transfers between HCB organizations" do
    today = Date.current
    transaction(12_00, date: today)
    transaction(-5_00, date: today)
    transaction(-40_00, date: today).update_columns(hcb_code: "HCB-500-1")
    transaction(40_00, date: today).update_columns(hcb_code: "HCB-550-1")

    totals = described_class.new(days: 1, today:).run

    expect(totals[:raised].pluck(:value)).to eq([12_00])
    expect(totals[:spent].pluck(:value)).to eq([5_00])
  end

  it "takes card refunds off spending instead of counting them as raised" do
    today = Date.current
    transaction(12_00, date: today)
    transaction(-30_00, date: today).update_columns(hcb_code: "HCB-600-1")
    transaction(10_00, date: today).update_columns(hcb_code: "HCB-600-2")
    transaction(4_00, date: today - 1.day).update_columns(hcb_code: "HCB-601-3")

    totals = described_class.new(days: 2, today:).run

    expect(totals[:raised].pluck(:value)).to eq([0, 12_00])
    # A day with only refunds spent nothing, rather than a negative amount.
    expect(totals[:spent].pluck(:value)).to eq([0, 20_00])
  end

  it "leaves out transactions excluded from stats" do
    event = create(:event)
    event.plan.update!(type: Event::Plan::HackClubAffiliate)
    transaction(12_00, date: Date.current, event: event.reload)

    totals = described_class.new(days: 1).run

    expect(totals[:raised]).to eq([{ date: Date.current.iso8601, value: 0 }])
  end
end
