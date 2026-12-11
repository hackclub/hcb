# frozen_string_literal: true

require "rails_helper"

RSpec.describe Ledger, type: :model do
  describe "associations" do
    it "belongs to event" do
      ledger = Ledger.new
      expect(ledger).to respond_to(:event)
    end

    it "belongs to card_grant" do
      ledger = Ledger.new
      expect(ledger).to respond_to(:card_grant)
    end

    it "has many mappings" do
      ledger = Ledger.new
      expect(ledger).to respond_to(:mappings)
    end

    it "has many items through mappings" do
      ledger = Ledger.new
      expect(ledger).to respond_to(:items)
    end

    describe "items association" do
      let(:ledger) do
        l = Ledger.new(primary: false)
        l.save(validate: false)
        l
      end
      let(:item1) { create(:ledger_item, memo: "Item 1") }
      let(:item2) { create(:ledger_item, memo: "Item 2") }
      let(:item3) { create(:ledger_item, memo: "Item 3") }

      it "returns items associated through mappings" do
        Ledger::Mapping.create!(
          ledger: ledger,
          ledger_item: item1,
          on_primary_ledger: false
        )
        Ledger::Mapping.create!(
          ledger: ledger,
          ledger_item: item2,
          on_primary_ledger: false
        )

        expect(ledger.items).to contain_exactly(item1, item2)
      end

      it "returns empty array when no mappings exist" do
        expect(ledger.items).to be_empty
      end

      it "only returns items mapped to this specific ledger" do
        other_ledger = Ledger.new(primary: false)
        other_ledger.save(validate: false)

        Ledger::Mapping.create!(
          ledger: ledger,
          ledger_item: item1,
          on_primary_ledger: false
        )
        Ledger::Mapping.create!(
          ledger: other_ledger,
          ledger_item: item2,
          on_primary_ledger: false
        )

        expect(ledger.items).to contain_exactly(item1)
        expect(other_ledger.items).to contain_exactly(item2)
      end
    end
  end

  describe "owner validation" do
    context "when primary is true" do
      context "with an event owner" do
        it "is valid" do
          event = create(:event)
          ledger = Ledger.new(primary: true, event: event)
          expect(ledger).to be_valid
        end
      end

      context "with a card_grant owner" do
        it "is valid" do
          card_grant = build_stubbed(:card_grant)
          ledger = Ledger.new(primary: true, card_grant_id: card_grant.id)
          expect(ledger).to be_valid
        end
      end

      context "with a legal_entity owner" do
        it "is valid" do
          legal_entity = build_stubbed(:legal_entity)
          ledger = Ledger.new(primary: true, legal_entity_id: legal_entity.id)
          expect(ledger).to be_valid
        end
      end

      context "with both event and legal_entity owners" do
        it "is not valid" do
          event = create(:event)
          legal_entity = build_stubbed(:legal_entity)
          ledger = Ledger.new(primary: true, event: event, legal_entity_id: legal_entity.id)
          expect(ledger).not_to be_valid
          expect(ledger.errors[:base]).to include("Primary ledger cannot have more than one owner")
        end
      end

      context "with both event and card_grant owners" do
        it "is not valid" do
          event = create(:event)
          card_grant = build_stubbed(:card_grant)
          ledger = Ledger.new(primary: true, event: event, card_grant_id: card_grant.id)
          expect(ledger).not_to be_valid
          expect(ledger.errors[:base]).to include("Primary ledger cannot have more than one owner")
        end
      end

      context "with no owner" do
        it "is not valid" do
          ledger = Ledger.new(primary: true)
          expect(ledger).not_to be_valid
          expect(ledger.errors[:base]).to include("Primary ledger must have an owner (event, card grant, or legal entity)")
        end
      end
    end

    context "when primary is false" do
      context "with no owner" do
        it "is valid" do
          ledger = Ledger.new(primary: false)
          expect(ledger).to be_valid
        end
      end

      context "with an event owner" do
        it "is not valid" do
          event = create(:event)
          ledger = Ledger.new(primary: false, event: event)
          expect(ledger).not_to be_valid
          expect(ledger.errors[:base]).to include("Non-primary ledger cannot have an owner")
        end
      end

      context "with a card_grant owner" do
        it "is not valid" do
          card_grant = build_stubbed(:card_grant)
          ledger = Ledger.new(primary: false, card_grant_id: card_grant.id)
          expect(ledger).not_to be_valid
          expect(ledger.errors[:base]).to include("Non-primary ledger cannot have an owner")
        end
      end

      context "with a legal_entity owner" do
        it "is not valid" do
          legal_entity = build_stubbed(:legal_entity)
          ledger = Ledger.new(primary: false, legal_entity_id: legal_entity.id)
          expect(ledger).not_to be_valid
          expect(ledger.errors[:base]).to include("Non-primary ledger cannot have an owner")
        end
      end

      context "with both owners" do
        it "is not valid" do
          event = create(:event)
          card_grant = build_stubbed(:card_grant)
          ledger = Ledger.new(primary: false, event: event, card_grant_id: card_grant.id)
          expect(ledger).not_to be_valid
          expect(ledger.errors[:base]).to include("Non-primary ledger cannot have an owner")
        end
      end
    end
  end

  describe "database constraint" do
    context "primary ledger" do
      it "enforces must have exactly one owner at database level" do
        # Test: primary with no owner should fail
        expect {
          ledger = Ledger.new(primary: true)
          ledger.save(validate: false)
        }.to raise_error(ActiveRecord::StatementInvalid)
      end

      it "enforces cannot have both owners at database level" do
        event = create(:event)
        card_grant = build_stubbed(:card_grant)

        # Test: primary with both owners should fail
        expect {
          ledger = Ledger.new(primary: true, event: event, card_grant_id: card_grant.id)
          ledger.save(validate: false)
        }.to raise_error(ActiveRecord::StatementInvalid)
      end

      it "allows primary with event owner" do
        event = create(:event)
        # Event automatically creates a ledger, so just verify it exists
        expect(event.ledger).to be_present
        expect(event.ledger.primary?).to be true
        expect(event.ledger.persisted?).to be true
      end

      it "allows primary with card_grant owner" do
        # Stub transfer_money to avoid disbursement side effects
        allow_any_instance_of(CardGrant).to receive(:transfer_money)

        card_grant = create(:card_grant)
        # CardGrant automatically creates a ledger, so just verify it exists
        expect(card_grant.ledger).to be_present
        expect(card_grant.ledger.primary?).to be true
        expect(card_grant.ledger.persisted?).to be true
      end
    end

    context "legal entity ledger" do
      it "allows primary with legal_entity owner" do
        legal_entity = create(:legal_entity)
        # LegalEntity automatically creates a ledger, so just verify it exists
        expect(legal_entity.ledger).to be_present
        expect(legal_entity.ledger.primary?).to be true
        expect(legal_entity.ledger.persisted?).to be true
      end

      it "enforces cannot have both event and legal_entity owners at database level" do
        event = create(:event)
        legal_entity = create(:legal_entity)
        legal_entity.ledger.destroy!

        expect {
          ledger = Ledger.new(primary: true, event: event, legal_entity: legal_entity)
          ledger.save(validate: false)
        }.to raise_error(ActiveRecord::StatementInvalid)
      end

      it "enforces cannot have legal_entity owner on a non-primary ledger at database level" do
        legal_entity = create(:legal_entity)

        expect {
          ledger = Ledger.new(primary: false, legal_entity: legal_entity)
          ledger.save(validate: false)
        }.to raise_error(ActiveRecord::StatementInvalid)
      end

      it "enforces one primary ledger per legal entity at database level" do
        legal_entity = create(:legal_entity)

        expect {
          ledger = Ledger.new(primary: true, legal_entity: legal_entity)
          ledger.save(validate: false)
        }.to raise_error(ActiveRecord::RecordNotUnique)
      end
    end

    context "non-primary ledger" do
      it "enforces cannot have event owner at database level" do
        event = create(:event)

        expect {
          ledger = Ledger.new(primary: false, event: event)
          ledger.save(validate: false)
        }.to raise_error(ActiveRecord::StatementInvalid)
      end

      it "enforces cannot have card_grant owner at database level" do
        card_grant = build_stubbed(:card_grant)

        expect {
          ledger = Ledger.new(primary: false, card_grant_id: card_grant.id)
          ledger.save(validate: false)
        }.to raise_error(ActiveRecord::StatementInvalid)
      end

      it "allows non-primary with no owner" do
        ledger = Ledger.new(primary: false)
        ledger.save(validate: false)
        expect(ledger.persisted?).to be true
      end
    end

    context "unique owner constraint" do
      it "enforces that an event can only have one primary ledger" do
        event = create(:event)

        # Event automatically creates a ledger after creation
        expect(event.ledger).to be_present

        # Try to create second primary ledger for same event - should fail
        expect {
          ledger2 = Ledger.new(primary: true, event: event)
          ledger2.save(validate: false)
        }.to raise_error(ActiveRecord::RecordNotUnique)
      end

      it "enforces that a card_grant can only have one primary ledger" do
        # Stub transfer_money to avoid disbursement side effects
        allow_any_instance_of(CardGrant).to receive(:transfer_money)

        card_grant = create(:card_grant)

        # CardGrant automatically creates a ledger after creation
        expect(card_grant.ledger).to be_present

        # Try to create second primary ledger for same card_grant - should fail
        expect {
          ledger2 = Ledger.new(primary: true, card_grant: card_grant)
          ledger2.save(validate: false)
        }.to raise_error(ActiveRecord::RecordNotUnique)
      end
    end
  end

  describe "#balance_cents" do
    let(:event) { create(:event) }

    let(:ledger) { event.ledger }

    it "returns zero when ledger has no items" do
      expect(ledger.balance_cents).to eq(0)
    end

    it "returns the sum of all item amounts" do
      ct1 = create(:canonical_transaction, amount_cents: 1000, date: Date.today, memo: "Transaction 1")
      ct2 = create(:canonical_transaction, amount_cents: 2500, date: Date.today, memo: "Transaction 2")
      ct3 = create(:canonical_transaction, amount_cents: -500, date: Date.today, memo: "Transaction 3")
      create(:canonical_event_mapping, canonical_transaction: ct1, event: ledger.event)
      create(:canonical_event_mapping, canonical_transaction: ct2, event: ledger.event)
      create(:canonical_event_mapping, canonical_transaction: ct3, event: ledger.event)
      item1 = create(:ledger_item, amount_cents: 1000, canonical_transactions: [ct1])
      item2 = create(:ledger_item, amount_cents: 2500, canonical_transactions: [ct2])
      item3 = create(:ledger_item, amount_cents: -500, canonical_transactions: [ct3])

      Ledger::Mapping.create!(ledger: ledger, ledger_item: item1, on_primary_ledger: true)
      Ledger::Mapping.create!(ledger: ledger, ledger_item: item2, on_primary_ledger: true)
      Ledger::Mapping.create!(ledger: ledger, ledger_item: item3, on_primary_ledger: true)

      expect(ledger.balance_cents).to eq(3000)
    end

    it "filters items by datetime when given a date range" do
      ct = create(:canonical_transaction, amount_cents: 1000, date: Date.current, memo: "Test Transaction")
      create(:canonical_event_mapping, canonical_transaction: ct, event: ledger.event)
      item = create(:ledger_item, amount_cents: 1000, canonical_transactions: [ct])
      Ledger::Mapping.create!(ledger: ledger, ledger_item: item, on_primary_ledger: true)

      expect(ledger.balance_cents(end_date: Date.current.end_of_day)).to eq(1000)
      expect(ledger.balance_cents(end_date: Date.yesterday.end_of_day)).to eq(0)
      expect(ledger.balance_cents(start_date: Date.current.beginning_of_day)).to eq(1000)
      expect(ledger.balance_cents(start_date: Date.tomorrow.beginning_of_day)).to eq(0)
    end

    it "returns a Money object" do
      ct = create(:canonical_transaction, amount_cents: 1000, date: Date.today, memo: "Test Transaction")
      create(:canonical_event_mapping, canonical_transaction: ct, event: ledger.event)
      item = create(:ledger_item, amount_cents: 1000, canonical_transactions: [ct])
      Ledger::Mapping.create!(ledger: ledger, ledger_item: item, on_primary_ledger: true)

      expect(ledger.balance).to be_a(Money)
      expect(ledger.balance.cents).to eq(1000)
    end
  end

  describe "#balance_by_date" do
    let(:ledger) { create(:event).ledger }

    def add_item(amount_cents, datetime:, ct_count: 1)
      item = create(:ledger_item)
      Ledger::Mapping.create!(ledger:, ledger_item: item, on_primary_ledger: true)
      item.update_columns(amount_cents:, datetime:, ct_count:)
    end

    it "is empty when the ledger has no items" do
      expect(ledger.balance_by_date).to eq({})
    end

    it "gives the balance at the end of each day with activity" do
      add_item(100_00, datetime: Time.zone.local(2026, 3, 1, 9))
      add_item(-30_00, datetime: Time.zone.local(2026, 3, 1, 17))
      add_item(-80_00, datetime: Time.zone.local(2026, 3, 4, 12))
      add_item(25_00, datetime: Time.zone.local(2026, 3, 9, 12))

      expect(ledger.balance_by_date).to eq(
        Date.new(2026, 3, 1) => 70_00,
        Date.new(2026, 3, 4) => -10_00,
        Date.new(2026, 3, 9) => 15_00
      )
      expect(ledger.balance_by_date.values.last).to eq(ledger.balance_cents)
    end

    it "only counts items that balance_cents counts" do
      add_item(100_00, datetime: Time.zone.local(2026, 3, 1, 9))
      add_item(50_00, datetime: Time.zone.local(2026, 3, 2, 9), ct_count: 0)
      other = create(:event).ledger
      item = create(:ledger_item)
      Ledger::Mapping.create!(ledger: other, ledger_item: item, on_primary_ledger: true)
      item.update_columns(amount_cents: 999_00, datetime: Time.zone.local(2026, 3, 2, 9), ct_count: 1)

      expect(ledger.balance_by_date).to eq(Date.new(2026, 3, 1) => 100_00)
    end
  end

  describe "#revenue_cents and #expenses_cents" do
    let(:event) { create(:event) }

    let(:ledger) { event.ledger }

    before do
      allow(ledger).to receive(:fronted_fee_balance_cents).and_return(0)
    end

    def add_item(amount_cents, category_slug: nil, datetime: Time.current, on: ledger)
      ct = create(:canonical_transaction, amount_cents:, date: datetime.to_date, memo: "Transaction of #{amount_cents}", category_slug:)
      create(:canonical_event_mapping, canonical_transaction: ct, event: on.event)
      item = create(:ledger_item, amount_cents:, datetime:, canonical_transactions: [ct])
      Ledger::Mapping.create!(ledger: on, ledger_item: item, on_primary_ledger: true)
      item
    end

    it "returns zero when the ledger has no items" do
      expect(ledger.revenue_cents).to eq(0)
      expect(ledger.expenses_cents).to eq(0)
    end

    it "totals the incoming items as revenue" do
      add_item(1000)
      add_item(2500)
      add_item(-500)

      expect(ledger.revenue_cents).to eq(3500)
    end

    it "totals the outgoing items as a positive expense amount" do
      add_item(1000)
      add_item(-500)
      add_item(-250)

      expect(ledger.expenses_cents).to eq(750)
    end

    it "counts the pending fiscal sponsorship fee as an expense" do
      add_item(-500)
      allow(ledger).to receive(:fronted_fee_balance_cents).and_return(700)

      expect(ledger.expenses_cents).to eq(1200)
    end

    it "does not count a fee credit as an expense" do
      add_item(-500)
      allow(ledger).to receive(:fronted_fee_balance_cents).and_return(-700)

      expect(ledger.expenses_cents).to eq(500)
    end

    it "leaves revenue minus expenses equal to the available balance" do
      add_item(2500)
      add_item(-500)
      allow(ledger).to receive(:fronted_fee_balance_cents).and_return(300)

      expect(ledger.revenue_cents - ledger.expenses_cents).to eq(ledger.available_balance_cents)
    end

    it "takes repayments off expenses instead of counting them as revenue" do
      add_item(2500)
      expense = add_item(-500)
      add_item(-300)
      repay_by_marking(expense, repaying: add_item(500))

      expect(ledger.revenue_cents).to eq(2500)
      expect(ledger.expenses_cents).to eq(300)
      expect(ledger.revenue_cents - ledger.expenses_cents).to eq(ledger.available_balance_cents)
    end

    it "takes repayment transfers off expenses" do
      add_item(2500)
      expense = add_item(-500)
      repay_by_transfer(expense, incoming: add_item(500))

      expect(ledger.revenue_cents).to eq(2500)
      expect(ledger.expenses_cents).to eq(0)
    end

    it "finds repayments by their links, whatever they're categorized as" do
      add_item(2500)
      first, second = add_item(-500), add_item(-200) # no category
      repay_by_marking(first, repaying: add_item(500, category_slug: "donations"))
      repay_by_transfer(second, incoming: add_item(200))
      add_item(100, category_slug: Repayment::CATEGORY_SLUG) # categorized by hand, but repays nothing

      expect(ledger.revenue_cents).to eq(2600)
      expect(ledger.expenses_cents).to eq(0)
    end

    # Another organization repays an expense here, and a third repays that
    # organization's side of the transfer.
    it "takes off a repayment whose sending side was itself repaid" do
      sender = create(:event).ledger
      allow(sender).to receive(:fronted_fee_balance_cents).and_return(0)
      expense = add_item(-500)
      repay_by_transfer(expense, incoming: add_item(500))
      repay_by_transfer(add_item(-500, on: sender), incoming: add_item(500, on: sender))

      expect(ledger.revenue_cents).to eq(0)
      expect(ledger.expenses_cents).to eq(0)
      expect(sender.revenue_cents).to eq(0)
      expect(sender.expenses_cents).to eq(0)
    end

    it "counts rejected and errored repayment transfers as revenue" do
      first, second = add_item(-500), add_item(-200)
      repay_by_transfer(first, incoming: add_item(500), state: :rejected)
      repay_by_transfer(second, incoming: add_item(200), state: :errored)

      expect(ledger.revenue_cents).to eq(700)
      expect(ledger.expenses_cents).to eq(700)
    end

    it "only takes repayments within the date range off revenue" do
      add_item(2500)
      repay_by_marking(add_item(-500), repaying: add_item(500, datetime: 2.days.ago))

      expect(ledger.revenue_cents).to eq(2500)
      expect(ledger.revenue_cents(start_date: Date.current.beginning_of_day)).to eq(2500)
      expect(ledger.revenue_cents(end_date: Date.yesterday.end_of_day)).to eq(0)
    end

    it "totals repayments once per date range" do
      repay_by_marking(add_item(-500), repaying: add_item(500))

      expect(ledger).to receive(:query_items).once.and_call_original
      2.times { ledger.repayments_received_cents }

      expect(ledger).to receive(:query_items).once.and_call_original
      2.times { ledger.repayments_received_cents(start_date: Date.current.beginning_of_day) }
    end

    it "filters revenue by datetime when given a date range" do
      add_item(1000)

      expect(ledger.revenue_cents(start_date: Date.current.beginning_of_day)).to eq(1000)
      expect(ledger.revenue_cents(start_date: Date.tomorrow.beginning_of_day)).to eq(0)
      expect(ledger.revenue_cents(end_date: Date.yesterday.end_of_day)).to eq(0)
    end

    it "ignores items on another ledger" do
      other_ledger = create(:event).ledger
      ct = create(:canonical_transaction, amount_cents: 1000, date: Date.today, memo: "Someone else's transaction")
      create(:canonical_event_mapping, canonical_transaction: ct, event: other_ledger.event)
      item = create(:ledger_item, amount_cents: 1000, canonical_transactions: [ct])
      Ledger::Mapping.create!(ledger: other_ledger, ledger_item: item, on_primary_ledger: true)

      expect(ledger.revenue_cents).to eq(0)
    end

    it "returns Money objects" do
      add_item(1000)
      add_item(-400)

      expect(ledger.revenue).to be_a(Money)
      expect(ledger.revenue.cents).to eq(1000)
      expect(ledger.expenses).to be_a(Money)
      expect(ledger.expenses.cents).to eq(400)
    end
  end

  describe "#fee_balance_cents" do
    it "returns 0 when the ledger has no event" do
      ledger = Ledger.new(primary: false)
      ledger.save(validate: false)

      expect(ledger.fee_balance_cents).to eq(0)
    end

    it "returns fees owed minus fees already paid" do
      event = create(:event)
      create(:fee, canonical_event_mapping: nil, memo: "Owed fee", event:, reason: :revenue, amount_cents_as_decimal: 500)
      allow(event.ledger).to receive(:total_fee_payments_cents).and_return(200)

      expect(event.ledger.fee_balance_cents).to eq(300)
    end

    it "is negative (a fee credit) when more has been paid than is currently owed" do
      event = create(:event)
      create(:fee, canonical_event_mapping: nil, memo: "Owed fee", event:, reason: :revenue, amount_cents_as_decimal: 100)
      allow(event.ledger).to receive(:total_fee_payments_cents).and_return(900)

      expect(event.ledger.fee_balance_cents).to eq(-800)
    end
  end

  describe "batch balances" do
    let(:event) { create(:event) }
    let(:event_with_fee_credit) { create(:event) }
    let(:empty_event) { create(:event) }
    let(:ledgers) { Event.includes(:ledger, :plan).where(id: [event, event_with_fee_credit, empty_event]).map(&:ledger) }

    before do
      # Accrued fees, a paid fee, an in-transit bank fee, and partially settled fronted income
      income = create(:canonical_transaction, event:, amount_cents: 1_000_00)
      create(:fee, event:, canonical_event_mapping: income.canonical_event_mapping, amount_cents_as_decimal: BigDecimal("7000.4"))

      paid_fee = create(:canonical_transaction, event:, amount_cents: -20_00)
      create(:fee, event:, canonical_event_mapping: paid_fee.canonical_event_mapping, amount_cents_as_decimal: 0, reason: "HACK CLUB FEE")

      bank_fee = create(:canonical_pending_transaction, amount_cents: -10_00, raw_pending_bank_fee_transaction: create(:raw_pending_bank_fee_transaction))
      create(:canonical_pending_event_mapping, canonical_pending_transaction: bank_fee, event:)

      fronted = create(:canonical_pending_transaction, amount_cents: 400_00, fronted: true)
      create(:canonical_pending_event_mapping, canonical_pending_transaction: fronted, event:)
      create(:canonical_transaction, event:, hcb_code: fronted.hcb_code, amount_cents: 150_00)

      # A fee credit, which must not add to the available balance
      create(:canonical_transaction, event: event_with_fee_credit, amount_cents: 250_00)
      credit = create(:canonical_transaction, event: event_with_fee_credit, amount_cents: -50_00)
      create(:fee, event: event_with_fee_credit, canonical_event_mapping: credit.canonical_event_mapping, amount_cents_as_decimal: 0, reason: "HACK CLUB FEE")
    end

    it "matches the single-ledger balances" do
      balances = described_class.balance_cents_by_id(ledgers)
      fronted_fee_balances = described_class.fronted_fee_balance_cents_by_id(ledgers)
      available_balances = described_class.available_balance_cents_by_id(ledgers)

      ledgers.each do |ledger|
        expect(balances.fetch(ledger.id, 0)).to eq(ledger.balance_cents)
        expect(fronted_fee_balances[ledger.id]).to eq(ledger.fronted_fee_balance_cents)
        expect(available_balances[ledger.id]).to eq(ledger.available_balance_cents)
      end
    end
  end
end
