# frozen_string_literal: true

require "rails_helper"

RSpec.describe BreakdownEngine::Heatmap do
  it "counts grouped transactions and pending transactions on their heatmap days" do
    travel_to(Time.zone.local(2025, 6, 10, 12)) do
      event = create(:event)
      start = Date.new(2024, 6, 9)
      last_day = Date.new(2025, 6, 15)
      separate, first, second, outside = [
        [start, 100], [start, -400], [start + 1, -200], [last_day + 1, 800],
      ].map do |date, amount_cents|
        create(:canonical_transaction, date:, amount_cents:).tap do |transaction|
          create(:canonical_event_mapping, event:, canonical_transaction: transaction)
        end
      end
      second.update_column(:hcb_code, first.hcb_code)
      outside.update_column(:hcb_code, separate.hcb_code)
      create(:canonical_pending_event_mapping, event:, canonical_pending_transaction: create(:canonical_pending_transaction, date: start, amount_cents: -600))
      create(:canonical_pending_event_mapping, event:, canonical_pending_transaction: create(:canonical_pending_transaction, date: last_day, amount_cents: 200, fronted: true))
      create(:canonical_pending_event_mapping, event:, canonical_pending_transaction: create(:canonical_pending_transaction, date: last_day + 1, amount_cents: 1000))

      result = described_class.new(event).run

      expect(result[:transactions_count]).to eq(4)
      expect(result[:heatmap]).to include(start.to_s => -300, (start + 1).to_s => 0, last_day.to_s => 200)
      expect(result[:heatmap]).not_to have_key((last_day + 1).to_s)
      expect(result.values_at(:maximum_positive_change, :maximum_negative_change)).to eq([200, -300])
    end
  end
end
