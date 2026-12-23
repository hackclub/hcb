# frozen_string_literal: true

require "rails_helper"

RSpec.describe SearchService::Engine do
  def search(query, user)
    described_class.new(SearchService::Parser.new(query).run, user).run
  end

  let(:user) { create(:user, full_name: "Orpheus Dino") }
  let(:event) { create(:event, name: "Outernet") }

  before { create(:organizer_position, user:, event:) }

  def transaction(amount_cents, event: self.event, date: Date.current)
    create(:canonical_transaction, amount_cents:, date:, memo: "Stickers").tap do |ct|
      create(:canonical_event_mapping, canonical_transaction: ct, event:)
    end
  end

  describe "transaction amount filters" do
    it "leaves out transactions that don't match the amount" do
      small = transaction(-5_00)
      transaction(-50_00)

      expect(search("@txn [amount < 10] Stickers", user)).to contain_exactly(small)
    end

    it "matches amounts whose cents aren't exact in floating point" do
      match = transaction(-19_99)
      transaction(-19_98)

      expect(search("@txn [amount = 19.99] Stickers", user)).to contain_exactly(match)
    end

    it "reads amounts with thousands separators" do
      transaction(-5_00)
      large = transaction(-1_500_00)

      expect(search("@txn [amount > $1,000] Stickers", user)).to contain_exactly(large)
    end

    it "reads amounts without a leading zero" do
      match = transaction(-50)
      transaction(-50_00)

      expect(search("@txn [amount = .50] Stickers", user)).to contain_exactly(match)
    end
  end

  describe "date filters" do
    it "filters transactions by their date" do
      before = transaction(-1_00, date: Date.new(2026, 3, 20))
      on = transaction(-2_00, date: Date.new(2026, 3, 21))
      after = transaction(-3_00, date: Date.new(2026, 3, 22))

      expect(search("@txn [date < 2026-03-21] Stickers", user)).to contain_exactly(before)
      expect(search("@txn [date <= 2026-03-21] Stickers", user)).to contain_exactly(before, on)
      expect(search("@txn [date = 2026-03-21] Stickers", user)).to contain_exactly(on)
      expect(search("@txn [date >= 2026-03-21] Stickers", user)).to contain_exactly(on, after)
      expect(search("@txn [date > 2026-03-21] Stickers", user)).to contain_exactly(after)
    end

    {
      "@org"           => ["Outernet", -> { event }],
      "@user"          => ["Orpheus", -> { user }],
      "@card"          => ["9876", -> { create(:stripe_card, :with_stripe_id, event:) }],
      "@reimbursement" => ["Stickers", -> { create(:reimbursement_report, name: "Stickers", user:, event:) }],
    }.each do |type, (name, record)|
      it "compares whole days for #{type}" do
        record = instance_exec(&record)

        # Early and late in the day, since these store a time as well as a date
        [Time.zone.local(2026, 3, 21, 0, 0), Time.zone.local(2026, 3, 21, 23, 59, 59)].each do |created_at|
          record.update_column(:created_at, created_at)

          ["= 2026-03-21", ">= 2026-03-21", "<= 2026-03-21", "> 2026-03-20", "< 2026-03-22"].each do |condition|
            expect(search("#{type} [date #{condition}] #{name}", user)).to contain_exactly(record), "expected #{condition} to match #{created_at}"
          end

          ["> 2026-03-21", "< 2026-03-21", "= 2026-03-20", "= 2026-03-22"].each do |condition|
            expect(search("#{type} [date #{condition}] #{name}", user)).to be_empty, "expected #{condition} not to match #{created_at}"
          end
        end
      end
    end
  end

  describe "chained queries" do
    let!(:match) { transaction(-5_00) }

    before do
      other_event = create(:event, name: "Robotics")
      create(:organizer_position, user:, event: other_event)
      transaction(-6_00, event: other_event)
    end

    it "only searches the organization that was found" do
      expect(search("@org Outernet @txn Stickers", user)).to contain_exactly(match)
    end

    it "finds nothing when the filters leave out every organization" do
      expect(search("@org [date < 2000-01-01] Outernet @txn Stickers", user)).to be_empty
    end

    it "finds nothing when the filters leave out every user" do
      expect(search("@user [date < 2000-01-01] Orpheus @txn Stickers", user)).to be_empty
    end
  end
end
