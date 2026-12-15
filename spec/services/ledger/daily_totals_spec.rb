# frozen_string_literal: true

require "rails_helper"

RSpec.describe Ledger::DailyTotals do
  def item(amount_cents, date:, event: create(:event), status: "settled", linked_object_type: nil)
    item = create(:ledger_item)
    Ledger::Mapping.create!(ledger: event.ledger, ledger_item: item, on_primary_ledger: true)
    # After mapping, which refreshes the item's cached columns.
    item.update_columns(amount_cents:, datetime: date.to_time(:utc) + 12.hours, status:, linked_object_type:, ct_count: 1)
    item
  end

  it "totals raised and spent (as a positive amount) for each day, oldest first" do
    today = Date.current
    event = create(:event)
    item(12_00, date: today, event:)
    item(-5_00, date: today, event:)
    item(3_00, date: today - 2.days, event:)
    item(7_00, date: today - 3.days, event:) # before the period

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
    item(12_00, date: today)
    item(-5_00, date: today)
    item(-40_00, date: today, linked_object_type: "Disbursement::Outgoing")
    item(40_00, date: today, linked_object_type: "Disbursement::Incoming")

    totals = described_class.new(days: 1, today:).run

    expect(totals[:raised].pluck(:value)).to eq([12_00])
    expect(totals[:spent].pluck(:value)).to eq([5_00])
  end

  it "takes card refunds and repayments off spending instead of counting them as raised" do
    today = Date.current
    event = create(:event)
    item(12_00, date: today, event:)
    item(-30_00, date: today, event:, linked_object_type: "CardCharge")
    item(10_00, date: today, event:, linked_object_type: "CardCharge")
    repaying = item(5_00, date: today, event:)
    allow(Repayment).to receive(:received_ledger_items).and_return(Ledger::Item.where(id: repaying.id))
    item(4_00, date: today - 1.day, event:, linked_object_type: "CardCharge")

    totals = described_class.new(days: 2, today:).run

    expect(totals[:raised].pluck(:value)).to eq([0, 12_00])
    # A day with only refunds spent nothing, rather than a negative amount.
    expect(totals[:spent].pluck(:value)).to eq([0, 15_00])
  end

  it "only counts settled items" do
    today = Date.current
    item(12_00, date: today, status: "pending")
    item(-5_00, date: today, status: "declined")

    totals = described_class.new(days: 1, today:).run

    expect(totals[:raised].pluck(:value)).to eq([0])
    expect(totals[:spent].pluck(:value)).to eq([0])
  end

  it "leaves out organizations excluded from stats" do
    event = create(:event)
    event.plan.update!(type: Event::Plan::HackClubAffiliate)
    item(12_00, date: Date.current, event: event.reload)

    totals = described_class.new(days: 1).run

    expect(totals[:raised]).to eq([{ date: Date.current.iso8601, value: 0 }])
  end
end
