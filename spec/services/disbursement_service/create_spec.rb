# frozen_string_literal: true

require "rails_helper"

RSpec.describe DisbursementService::Create do
  it "runs successfully" do
    freeze_time

    requestor = create(:user)
    source_event = create(:event, :with_positive_balance)
    create(:organizer_position, event: source_event, user: requestor)

    destination_event = create(:event)

    disbursement = described_class.new(
      transfer_type: "transfer",
      name: "Boba Drops",
      amount: "123.45",
      requested_by_id: requestor.id,
      source_event_id: source_event.id,
      destination_event_id: destination_event.id,
    ).run

    expect(disbursement).to be_a(Disbursement)
    expect(disbursement).to be_reviewing
    expect(disbursement.name).to eq("Boba Drops")
    expect(disbursement.amount).to eq(123_45)
    expect(disbursement.requested_by).to eq(requestor)
    expect(disbursement.source_event).to eq(source_event)
    expect(disbursement.destination_event).to eq(destination_event)
    expect(disbursement.source_subledger).to be_nil
    expect(disbursement.destination_subledger).to be_nil
    expect(disbursement.scheduled_on).to be_nil
    expect(disbursement.should_charge_fee).to eq(false)
    expect(disbursement.source_transaction_category.slug).to eq("internal-transfer")
    expect(disbursement.destination_transaction_category.slug).to eq("internal-transfer")

    pending_outgoing = disbursement.raw_pending_outgoing_disbursement_transaction
    expect(pending_outgoing.amount_cents).to eq(-123_45)
    expect(pending_outgoing.date_posted).to eq(Date.current)

    cpt_outgoing = pending_outgoing.canonical_pending_transaction
    expect(cpt_outgoing.event).to eq(source_event)
    expect(cpt_outgoing.amount_cents).to eq(-123_45)
    expect(cpt_outgoing.memo).to eq("Outgoing transfer")
    expect(cpt_outgoing.custom_memo).to be_nil
    expect(cpt_outgoing.date).to eq(Date.current)
    expect(cpt_outgoing.fronted).to eq(false)
    expect(cpt_outgoing.hcb_code).to eq("HCB-500-#{disbursement.id}")
    expect(cpt_outgoing.category.slug).to eq("internal-transfer")

    pending_incoming = disbursement.raw_pending_incoming_disbursement_transaction
    expect(pending_incoming.amount_cents).to eq(123_45)
    expect(pending_incoming.date_posted).to eq(Date.current)

    cpt_incoming = pending_incoming.canonical_pending_transaction
    expect(cpt_incoming.event).to eq(destination_event)
    expect(cpt_incoming.amount_cents).to eq(123_45)
    expect(cpt_incoming.memo).to eq("Incoming transfer")
    expect(cpt_incoming.custom_memo).to be_nil
    expect(cpt_incoming.date).to eq(Date.current)
    expect(cpt_incoming.fronted).to eq(false)
    expect(cpt_incoming.hcb_code).to eq("HCB-550-#{disbursement.id}")
    expect(cpt_incoming.category.slug).to eq("internal-transfer")
  end

  it "auto-approves when requested by an admin" do
    requestor = create(:user, :make_admin)
    create(:governance_admin_transfer_limit, user: requestor)
    source_event = create(:event, :with_positive_balance)
    create(:organizer_position, event: source_event, user: requestor)

    destination_event = create(:event)

    disbursement = described_class.new(
      transfer_type: "transfer",
      name: "Boba Drops",
      amount: "123.45",
      requested_by_id: requestor.id,
      source_event_id: source_event.id,
      destination_event_id: destination_event.id,
    ).run

    expect(disbursement).to be_a(Disbursement)
    expect(disbursement).to be_pending
    expect(disbursement.fulfilled_by).to eq(requestor)
  end

  it "skips the incoming transaction when scheduled" do
    freeze_time

    requestor = create(:user)
    source_event = create(:event, :with_positive_balance)
    create(:organizer_position, event: source_event, user: requestor)

    destination_event = create(:event)

    disbursement = described_class.new(
      transfer_type: "transfer",
      name: "Boba Drops",
      amount: "123.45",
      requested_by_id: requestor.id,
      source_event_id: source_event.id,
      destination_event_id: destination_event.id,
      scheduled_on: Date.today + 7
    ).run

    expect(disbursement).to be_a(Disbursement)
    expect(disbursement.scheduled_on).to eq(Date.today + 7)

    expect(
      disbursement
        .raw_pending_outgoing_disbursement_transaction
        .canonical_pending_transaction
    ).to be_present

    expect(disbursement.raw_pending_incoming_disbursement_transaction).to be_nil
  end

  it "applies transaction categories when provided" do
    requestor = create(:user)
    source_event = create(:event, :with_positive_balance)
    create(:organizer_position, event: source_event, user: requestor)

    destination_event = create(:event)

    disbursement = described_class.new(
      transfer_type: "transfer",
      name: "Boba Drops",
      amount: "123.45",
      requested_by_id: requestor.id,
      source_event_id: source_event.id,
      destination_event_id: destination_event.id,
      source_transaction_category_slug: "donations",
      destination_transaction_category_slug: "fundraising",
    ).run

    expect(disbursement).to be_a(Disbursement)
    expect(disbursement.source_transaction_category.slug).to eq("donations")
    expect(disbursement.destination_transaction_category.slug).to eq("fundraising")

    expect(
      disbursement
        .raw_pending_outgoing_disbursement_transaction
        .canonical_pending_transaction
        .category
        .slug
    ).to eq("donations")

    expect(
      disbursement
        .raw_pending_incoming_disbursement_transaction
        .canonical_pending_transaction
        .category
        .slug
    ).to eq("fundraising")
  end

  describe "subledger disbursements" do
    before do
      # Stub transfer_money to avoid disbursement side effects when creating
      # card grants (subledgers need card grants for memo generation)
      allow_any_instance_of(CardGrant).to receive(:transfer_money)
    end

    # Helper to fund a subledger with a positive balance
    def fund_subledger(subledger, amount_cents:)
      ct = create(:canonical_transaction, amount_cents: amount_cents)
      create(:canonical_event_mapping, canonical_transaction: ct, event: subledger.event, subledger: subledger)
    end

    it "creates disbursement with source_subledger" do
      freeze_time

      requestor = create(:user)
      source_event = create(:event)
      source_subledger = create(:card_grant, event: source_event).subledger
      fund_subledger(source_subledger, amount_cents: 10000)
      create(:organizer_position, event: source_event, user: requestor)

      destination_event = create(:event)

      disbursement = described_class.new(
        transfer_type: "transfer",
        name: "Subledger Transfer",
        amount: "50.00",
        requested_by_id: requestor.id,
        source_event_id: source_event.id,
        destination_event_id: destination_event.id,
        source_subledger_id: source_subledger.id,
      ).run

      expect(disbursement).to be_a(Disbursement)
      expect(disbursement.source_subledger).to eq(source_subledger)
      expect(disbursement.destination_subledger).to be_nil
    end

    it "creates disbursement with destination_subledger" do
      freeze_time

      requestor = create(:user)
      source_event = create(:event, :with_positive_balance)
      create(:organizer_position, event: source_event, user: requestor)

      destination_event = create(:event)
      destination_subledger = create(:card_grant, event: destination_event).subledger

      disbursement = described_class.new(
        transfer_type: "transfer",
        name: "Subledger Transfer",
        amount: "50.00",
        requested_by_id: requestor.id,
        source_event_id: source_event.id,
        destination_event_id: destination_event.id,
        destination_subledger_id: destination_subledger.id,
      ).run

      expect(disbursement).to be_a(Disbursement)
      expect(disbursement.source_subledger).to be_nil
      expect(disbursement.destination_subledger).to eq(destination_subledger)
    end

    it "allows same event with different subledgers (subledger transfer)" do
      freeze_time

      requestor = create(:user)
      event = create(:event)
      source_subledger = create(:card_grant, event: event).subledger
      destination_subledger = create(:card_grant, event: event).subledger
      fund_subledger(source_subledger, amount_cents: 10000)
      create(:organizer_position, event: event, user: requestor)

      disbursement = described_class.new(
        transfer_type: "transfer",
        name: "Subledger to Subledger",
        amount: "25.00",
        requested_by_id: requestor.id,
        source_event_id: event.id,
        destination_event_id: event.id,
        source_subledger_id: source_subledger.id,
        destination_subledger_id: destination_subledger.id,
      ).run

      expect(disbursement).to be_a(Disbursement)
      expect(disbursement.source_event).to eq(event)
      expect(disbursement.destination_event).to eq(event)
      expect(disbursement.source_subledger).to eq(source_subledger)
      expect(disbursement.destination_subledger).to eq(destination_subledger)
    end

    it "auto-approves same-event subledger transfers" do
      freeze_time

      requestor = create(:user)
      event = create(:event)
      source_subledger = create(:card_grant, event: event).subledger
      destination_subledger = create(:card_grant, event: event).subledger
      fund_subledger(source_subledger, amount_cents: 10000)
      create(:organizer_position, event: event, user: requestor)

      disbursement = described_class.new(
        transfer_type: "transfer",
        name: "Auto-approved Subledger Transfer",
        amount: "25.00",
        requested_by_id: requestor.id,
        source_event_id: event.id,
        destination_event_id: event.id,
        source_subledger_id: source_subledger.id,
        destination_subledger_id: destination_subledger.id,
      ).run

      expect(disbursement).to be_pending
    end
  end

  describe "edge cases" do
    it "raises error for demo destination event" do
      requestor = create(:user)
      source_event = create(:event, :with_positive_balance)
      create(:organizer_position, event: source_event, user: requestor)

      demo_event = create(:event, :demo_mode)

      expect {
        described_class.new(
          transfer_type: "transfer",
          name: "Demo Transfer",
          amount: "100.00",
          requested_by_id: requestor.id,
          source_event_id: source_event.id,
          destination_event_id: demo_event.id,
        ).run
      }.to raise_error(ActiveRecord::RecordInvalid, /cannot be a demo event/)
    end

    it "raises error for demo source event" do
      requestor = create(:user)
      demo_event = create(:event, :demo_mode, :with_positive_balance)
      create(:organizer_position, event: demo_event, user: requestor)

      destination_event = create(:event)

      expect {
        described_class.new(
          transfer_type: "transfer",
          name: "Demo Transfer",
          amount: "100.00",
          requested_by_id: requestor.id,
          source_event_id: demo_event.id,
          destination_event_id: destination_event.id,
        ).run
      }.to raise_error(ActiveRecord::RecordInvalid, /cannot be a demo event/)
    end

    it "raises error for frozen source event" do
      requestor = create(:user)
      frozen_event = create(:event, :with_positive_balance)
      frozen_event.update!(financially_frozen: true)
      create(:organizer_position, event: frozen_event, user: requestor)

      destination_event = create(:event)

      expect {
        described_class.new(
          transfer_type: "transfer",
          name: "Frozen Transfer",
          amount: "100.00",
          requested_by_id: requestor.id,
          source_event_id: frozen_event.id,
          destination_event_id: destination_event.id,
        ).run
      }.to raise_error(ActiveRecord::RecordInvalid, /is currently frozen/)
    end

    it "raises error for scheduled date in the past" do
      requestor = create(:user)
      source_event = create(:event, :with_positive_balance)
      create(:organizer_position, event: source_event, user: requestor)

      destination_event = create(:event)

      expect {
        described_class.new(
          transfer_type: "transfer",
          name: "Past Scheduled Transfer",
          amount: "100.00",
          requested_by_id: requestor.id,
          source_event_id: source_event.id,
          destination_event_id: destination_event.id,
          scheduled_on: 1.day.ago.to_date,
        ).run
      }.to raise_error(ActiveRecord::RecordInvalid, /must be in the future/)
    end

    it "raises error for scheduled date today" do
      requestor = create(:user)
      source_event = create(:event, :with_positive_balance)
      create(:organizer_position, event: source_event, user: requestor)

      destination_event = create(:event)

      expect {
        described_class.new(
          transfer_type: "transfer",
          name: "Today Scheduled Transfer",
          amount: "100.00",
          requested_by_id: requestor.id,
          source_event_id: source_event.id,
          destination_event_id: destination_event.id,
          scheduled_on: Date.today,
        ).run
      }.to raise_error(ActiveRecord::RecordInvalid, /must be in the future/)
    end

    it "allows scheduled date in the future" do
      requestor = create(:user)
      source_event = create(:event, :with_positive_balance)
      create(:organizer_position, event: source_event, user: requestor)

      destination_event = create(:event)
      future_date = 1.week.from_now.to_date

      disbursement = described_class.new(
        transfer_type: "transfer",
        name: "Future Scheduled Transfer",
        amount: "100.00",
        requested_by_id: requestor.id,
        source_event_id: source_event.id,
        destination_event_id: destination_event.id,
        scheduled_on: future_date,
      ).run

      expect(disbursement).to be_a(Disbursement)
      expect(disbursement.scheduled_on).to eq(future_date)
    end

    it "raises error for same source and destination event without subledgers" do
      requestor = create(:user)
      event = create(:event, :with_positive_balance)
      create(:organizer_position, event: event, user: requestor)

      expect {
        described_class.new(
          transfer_type: "transfer",
          name: "Same Event Transfer",
          amount: "100.00",
          requested_by_id: requestor.id,
          source_event_id: event.id,
          destination_event_id: event.id,
        ).run
      }.to raise_error(ActiveRecord::RecordInvalid, /must be different than source event/)
    end

    it "raises error for insufficient funds" do
      requestor = create(:user)
      source_event = create(:event) # No positive balance
      create(:organizer_position, event: source_event, user: requestor)

      destination_event = create(:event)

      expect {
        described_class.new(
          transfer_type: "transfer",
          name: "No Funds Transfer",
          amount: "100.00",
          requested_by_id: requestor.id,
          source_event_id: source_event.id,
          destination_event_id: destination_event.id,
        ).run
      }.to raise_error(DisbursementService::Create::UserError, /don't have enough money/)
    end

    it "raises error for zero amount" do
      requestor = create(:user)
      source_event = create(:event, :with_positive_balance)
      create(:organizer_position, event: source_event, user: requestor)

      destination_event = create(:event)

      expect {
        described_class.new(
          transfer_type: "transfer",
          name: "Zero Amount Transfer",
          amount: "0",
          requested_by_id: requestor.id,
          source_event_id: source_event.id,
          destination_event_id: destination_event.id,
        ).run
      }.to raise_error(ArgumentError, /must be greater than 0/)
    end

    it "raises error for negative amount" do
      requestor = create(:user)
      source_event = create(:event, :with_positive_balance)
      create(:organizer_position, event: source_event, user: requestor)

      destination_event = create(:event)

      expect {
        described_class.new(
          transfer_type: "transfer",
          name: "Negative Amount Transfer",
          amount: "-50.00",
          requested_by_id: requestor.id,
          source_event_id: source_event.id,
          destination_event_id: destination_event.id,
        ).run
      }.to raise_error(ArgumentError, /must be greater than 0/)
    end
  end


  describe "idempotency keys" do
    let(:requestor) { create(:user) }
    let(:source_event) { create(:event, :with_positive_balance) }
    let(:destination_event) { create(:event) }

    before { create(:organizer_position, event: source_event, user: requestor) }

    def run(**overrides)
      service = described_class.new(
        transfer_type: "transfer",
        name: "Boba Drops",
        amount: "600.00",
        requested_by_id: requestor.id,
        source_event_id: source_event.id,
        destination_event_id: destination_event.id,
        idempotency_key: "order-1234",
        **overrides
      )
      [service.run, service]
    end

    it "stores the key on the disbursement" do
      disbursement, service = run

      expect(disbursement.idempotency_key).to eq("order-1234")
      expect(service).not_to be_replayed
    end

    it "returns the existing disbursement on replay, even once the balance can no longer cover it" do
      first, = run
      expect(source_event.balance_available_v2_cents).to be < 600_00

      second, service = run

      expect(second).to eq(first)
      expect(service).to be_replayed
      expect(Disbursement.count).to eq(1)
    end

    it "raises when the key is reused with different parameters" do
      run

      expect { run(amount: "1.00") }.to raise_error(Errors::IdempotencyKeyMismatch, /amount/)
      expect { run(name: "Not Boba") }.to raise_error(Errors::IdempotencyKeyMismatch, /name/)
      expect { run(destination_event_id: create(:event).id) }.to raise_error(Errors::IdempotencyKeyMismatch, /destination/)
      expect(Disbursement.count).to eq(1)
    end

    it "scopes keys to the source event" do
      other_source = create(:event, :with_positive_balance)
      create(:organizer_position, event: other_source, user: requestor)

      first, = run
      second, service = run(source_event_id: other_source.id)

      expect(second).not_to eq(first)
      expect(service).not_to be_replayed
    end

    it "does not claim a key when creation fails" do
      expect { run(amount: "5000.00") }.to raise_error(DisbursementService::Create::UserError)
      expect(Disbursement.count).to eq(0)

      disbursement, service = run
      expect(disbursement.idempotency_key).to eq("order-1234")
      expect(service).not_to be_replayed
    end

    it "creates separate disbursements when no key is given" do
      run(idempotency_key: nil, amount: "1.00")
      run(idempotency_key: nil, amount: "1.00")

      expect(Disbursement.count).to eq(2)
    end

    it "treats a blank key as no key at all" do
      run(idempotency_key: "", amount: "1.00")
      run(idempotency_key: "", amount: "1.00")

      expect(Disbursement.count).to eq(2)
      expect(Disbursement.pluck(:idempotency_key)).to all(be_nil)
    end

    it "scopes keys to the requester" do
      other_requestor = create(:user)
      create(:organizer_position, event: source_event, user: other_requestor)

      first, = run(amount: "1.00")
      second, service = run(amount: "1.00", requested_by_id: other_requestor.id)

      expect(second).not_to eq(first)
      expect(service).not_to be_replayed
      expect(second.requested_by).to eq(other_requestor)
    end

    it "does not raise a mismatch against another requester's key" do
      run(amount: "1.00")

      expect { run(amount: "2.00", requested_by_id: create(:user).id) }.not_to raise_error
    end
  end
end

RSpec.describe DisbursementService::Create, "transfer types" do
  let(:requestor) { create(:user) }
  let(:source_event) { create(:event, :with_positive_balance) }
  let(:destination_event) { create(:event) }

  before { create(:organizer_position, event: source_event, user: requestor) }

  def create_disbursement(amount: "100.00", **options)
    described_class.new(
      name: "Test",
      amount:,
      requested_by_id: requestor.id,
      source_event_id: source_event.id,
      destination_event_id: destination_event.id,
      **options
    ).run
  end

  def categories(disbursement)
    [
      disbursement.raw_pending_outgoing_disbursement_transaction.canonical_pending_transaction.category&.slug,
      disbursement.raw_pending_incoming_disbursement_transaction.canonical_pending_transaction.category&.slug
    ]
  end

  it "requires a transfer type" do
    expect { create_disbursement }.to raise_error(DisbursementService::Create::UserError, /what kind of transfer/)
  end

  it "categorizes a transfer as an internal transfer on both sides" do
    disbursement = create_disbursement(transfer_type: "transfer")

    expect(disbursement).to be_transfer_type_transfer
    expect(categories(disbursement)).to eq(["internal-transfer", "internal-transfer"])
  end

  it "records the ledgers the transfer moves money between" do
    disbursement = create_disbursement(transfer_type: "transfer").reload

    expect(disbursement.source_ledger).to eq(source_event.ledger)
    expect(disbursement.destination_ledger).to eq(destination_event.ledger)
  end

  # Transfer-type, HQ-only, and income-only categories would misreport what the money was for (#15894).
  it "rejects a payment without an allowed category" do
    [nil, "internal-transfer", "repayment", "hcb-revenue", "fiscal-sponsorship-fees", "donations", "made-up"].each do |slug|
      expect { create_disbursement(transfer_type: "payment", payment_category_slug: slug) }.to raise_error(DisbursementService::Create::UserError, "Choose a category for this payment.")
    end
  end

  # An admin may skip the allowlist, but a payment left uncategorized would misreport both ledgers (#15894).
  it "requires an admin to categorize a payment, by its category or both overrides" do
    requestor.update!(access_level: :admin)

    expect { create_disbursement(transfer_type: "payment", source_transaction_category_slug: "rent") }.to raise_error(DisbursementService::Create::UserError, "Choose a category for this payment.")
    expect { create_disbursement(transfer_type: "payment", payment_category_slug: "rnet") }.to raise_error(DisbursementService::Create::UserError, "Choose a category for this payment.")

    disbursement = create_disbursement(transfer_type: "payment", source_transaction_category_slug: "rent", destination_transaction_category_slug: "venue")
    expect(categories(disbursement)).to eq(["rent", "venue"])
  end

  describe "repayments" do
    let!(:expense) { create(:canonical_transaction, event: destination_event, amount_cents: -100_00, category_slug: "food-fun") }

    it "repays an expense in parts, each transfer taking its category" do
      first = create_disbursement(amount: "60.00", transfer_type: "repayment", repaid_ledger_item_id: expense.ledger_item.id)

      expect(first.repayment.amount_cents).to eq(60_00)
      expect(categories(first)).to eq(["food-fun", "food-fun"])
      expect(expense.ledger_item.unrepaid_cents).to eq(40_00)
      expect(Repayment.unrepaid_ledger_items(destination_event)).to include(expense.ledger_item)

      second = create_disbursement(amount: "40.00", transfer_type: "repayment", repaid_ledger_item_id: expense.ledger_item.id)

      expect(categories(second)).to eq(["food-fun", "food-fun"])
      expect(expense.reload.category.slug).to eq("food-fun")
      expect(expense.ledger_item.repayment_disbursements).to contain_exactly(first, second)
      expect(expense.ledger_item.unrepaid_cents).to eq(0)
      expect(Repayment.unrepaid_ledger_items(destination_event)).not_to include(expense.ledger_item)
      expect {
        create_disbursement(amount: "0.01", transfer_type: "repayment", repaid_ledger_item_id: expense.ledger_item.id)
      }.to raise_error(ActiveRecord::RecordInvalid, /already been repaid/)
    end

    it "can't repay more than is left to repay" do
      create_disbursement(amount: "60.00", transfer_type: "repayment", repaid_ledger_item_id: expense.ledger_item.id)

      expect {
        create_disbursement(amount: "40.01", transfer_type: "repayment", repaid_ledger_item_id: expense.ledger_item.id)
      }.to raise_error(ActiveRecord::RecordInvalid, /\$40\.00 left to repay/)
      expect(expense.ledger_item.repayments.count).to eq(1)
    end

    it "keeps an expense and every partial repayment of it on one category" do
      first = create_disbursement(amount: "60.00", transfer_type: "repayment", repaid_ledger_item_id: expense.ledger_item.id)
      second = create_disbursement(amount: "40.00", transfer_type: "repayment", repaid_ledger_item_id: expense.ledger_item.id)

      Repayment::Chain.set_category!(expense.reload, slug: "venue")
      expect([*categories(first), *categories(second)]).to all(eq("venue"))
      expect([first.reload.source_transaction_category.slug, second.reload.destination_transaction_category.slug]).to eq(["venue", "venue"])

      # From either partial repayment's side, too.
      Repayment::Chain.set_category!(second.raw_pending_incoming_disbursement_transaction.canonical_pending_transaction, slug: "rent")
      expect(expense.reload.category.slug).to eq("rent")
      expect([*categories(first.reload), *categories(second.reload)]).to all(eq("rent"))

      Repayment::Chain.set_category!(first.raw_pending_outgoing_disbursement_transaction.canonical_pending_transaction, slug: "food-fun")
      expect(expense.reload.category.slug).to eq("food-fun")
      expect([*categories(first.reload), *categories(second.reload)]).to all(eq("food-fun"))
    end

    it "gives both sides of the transfer the expense's category" do
      disbursement = create_disbursement(transfer_type: "repayment", repaid_ledger_item_id: expense.ledger_item.id)

      expect(categories(disbursement)).to eq(["food-fun", "food-fun"])
      expect(expense.reload.category.slug).to eq("food-fun")
      expect(disbursement.repaid_ledger_item).to eq(expense.ledger_item)
      expect(expense.ledger_item.repayment_disbursements).to eq([disbursement])
      expect(disbursement.repayment.amount_cents).to eq(100_00)
      expect(disbursement.repayment.disbursement).to eq(disbursement)
    end

    it "can't repay more than the expense cost" do
      expect {
        create_disbursement(amount: "100.01", transfer_type: "repayment", repaid_ledger_item_id: expense.ledger_item.id)
      }.to raise_error(ActiveRecord::RecordInvalid, /\$100\.00 left to repay/)
      expect(expense.reload.category.slug).to eq("food-fun")
    end

    it "can't repay a transaction twice" do
      create_disbursement(transfer_type: "repayment", repaid_ledger_item_id: expense.ledger_item.id)

      expect {
        create_disbursement(transfer_type: "repayment", repaid_ledger_item_id: expense.ledger_item.id)
      }.to raise_error(ActiveRecord::RecordInvalid, /already been repaid/)
    end

    it "can't repay another organization's transaction" do
      other_expense = create(:canonical_transaction, event: create(:event), amount_cents: -100_00)

      expect {
        create_disbursement(transfer_type: "repayment", repaid_ledger_item_id: other_expense.ledger_item.id)
      }.to raise_error(ActiveRecord::RecordInvalid, /must be an expense/)
    end

    it "repays a pending transaction, which keeps its category after it settles" do
      # Factory transactions fall back to an `HCB-000-<id>` code, and CTs and
      # CPTs have separate id sequences. If this CPT's id matched the source
      # event's funding CT, they'd share a ledger item and the source event's
      # balance would move to the destination. Pick an id no CT can share.
      pending_expense = create(:canonical_pending_transaction, id: [CanonicalTransaction.maximum(:id).to_i, CanonicalPendingTransaction.maximum(:id).to_i].max + 1_000, event: destination_event, amount_cents: -100_00, category_slug: "food-fun")
      expect(pending_expense.ledger_item.reload).to be_pending

      disbursement = create_disbursement(transfer_type: "repayment", repaid_ledger_item_id: pending_expense.ledger_item.id)
      expect(categories(disbursement)).to eq(["food-fun", "food-fun"])
      expect(pending_expense.reload.category.slug).to eq("food-fun")

      settled = create(:canonical_transaction, ledger_item: pending_expense.ledger_item, amount_cents: -100_00)
      CanonicalPendingTransactionService::Settle.new(canonical_transaction: settled, canonical_pending_transaction: pending_expense).run!
      expect(settled.reload.category.slug).to eq("food-fun")
    end

    [[-120_00, 20_00], [-80_00, 0]].each do |settled_cents, left_cents|
      it "leaves #{Money.from_cents(left_cents).format} to repay when a repaid pending expense settles for #{Money.from_cents(-settled_cents).format}" do
        pending_expense = create(:canonical_pending_transaction, id: [CanonicalTransaction.maximum(:id).to_i, CanonicalPendingTransaction.maximum(:id).to_i].max + 1_000, event: destination_event, amount_cents: -100_00, category_slug: "food-fun")
        create_disbursement(transfer_type: "repayment", repaid_ledger_item_id: pending_expense.ledger_item.id)

        settled = create(:canonical_transaction, ledger_item: pending_expense.ledger_item, amount_cents: settled_cents)
        CanonicalPendingTransactionService::Settle.new(canonical_transaction: settled, canonical_pending_transaction: pending_expense).run!
        item = pending_expense.ledger_item.reload

        expect(item.amount_cents).to eq(settled_cents)
        expect(item.unrepaid_cents).to eq(left_cents)
        expect(Repayment.unrepaid_ledger_items(destination_event).include?(item)).to eq(left_cents.positive?)
      end
    end

    it "frees the expense to be repaid again when the repayment is rejected" do
      disbursement = create_disbursement(transfer_type: "repayment", repaid_ledger_item_id: expense.ledger_item.id)

      disbursement.mark_rejected!(create(:user, :make_admin))

      expect(expense.reload.category.slug).to eq("food-fun")
      expect(expense.ledger_item.repayments.not_failed).to be_empty
    end

    it "frees the expense to be repaid again when the repayment errors" do
      disbursement = create_disbursement(transfer_type: "repayment", repaid_ledger_item_id: expense.ledger_item.id)
      disbursement.mark_approved!(create(:user, :make_admin))

      disbursement.mark_errored!

      expect(expense.reload.category.slug).to eq("food-fun")
      expect(expense.ledger_item.repayments.not_failed).to be_empty
    end

    it "applies an admin's override to the whole chain, expense included" do
      requestor.update!(access_level: :admin)
      disbursement = create_disbursement(transfer_type: "repayment", repaid_ledger_item_id: expense.ledger_item.id, source_transaction_category_slug: "venue")

      expect(categories(disbursement)).to eq(["venue", "venue"])
      expect(expense.reload.category.slug).to eq("venue")
    end

    it "puts the expense back when a transfer with an admin's override is rejected or errors" do
      requestor.update!(access_level: :admin)

      rejected = create_disbursement(transfer_type: "repayment", repaid_ledger_item_id: expense.ledger_item.id, source_transaction_category_slug: "venue")
      rejected.mark_rejected!(create(:user, :make_admin))
      expect(expense.reload.category.slug).to eq("food-fun")
      expect(expense.category_mapping).to be_automatic

      errored = create_disbursement(transfer_type: "repayment", repaid_ledger_item_id: expense.ledger_item.id, source_transaction_category_slug: "venue")
      errored.mark_approved!(create(:user, :make_admin))
      errored.mark_errored!
      expect(expense.reload.category.slug).to eq("food-fun")
      expect(expense.category_mapping).to be_automatic
    end

    it "puts an earlier repayment transfer back too when a later override is rejected" do
      create(:canonical_transaction, event: destination_event, amount_cents: 200_00)
      create(:organizer_position, event: destination_event, user: requestor)
      first = create_disbursement(transfer_type: "repayment", repaid_ledger_item_id: expense.ledger_item.id)
      first.update_columns(aasm_state: "deposited")
      requestor.update!(access_level: :admin)

      reversal = create_disbursement(
        source_event_id: destination_event.id,
        destination_event_id: source_event.id,
        transfer_type: "repayment",
        repaid_ledger_item_id: first.outgoing_disbursement.ledger_item.id,
        source_transaction_category_slug: "venue"
      )
      expect(expense.reload.category.slug).to eq("venue")

      reversal.mark_rejected!(create(:user, :make_admin))

      expect(expense.reload.category.slug).to eq("food-fun")
      expect(categories(first.reload)).to eq(["food-fun", "food-fun"])
      expect(first.source_transaction_category.slug).to eq("food-fun")
    end

    it "keeps a category someone set after an admin's override when the transfer is rejected" do
      requestor.update!(access_level: :admin)
      disbursement = create_disbursement(transfer_type: "repayment", repaid_ledger_item_id: expense.ledger_item.id, source_transaction_category_slug: "venue")
      Repayment::Chain.set_category!(expense.reload, slug: "rent")

      disbursement.mark_rejected!(create(:user, :make_admin))

      expect(expense.reload.category.slug).to eq("rent")
      expect(expense.category_mapping).to be_manual
    end

    it "restores a settled expense's category when its pending transaction had none and an override is rejected" do
      TransactionCategoryService.new(model: expense).set!(slug: "venue", assignment_strategy: "manual")
      pending = create(:canonical_pending_transaction, ledger_item: expense.ledger_item, amount_cents: -100_00)
      create(:canonical_pending_settled_mapping, canonical_pending_transaction: pending, canonical_transaction: expense)
      expense.ledger_item.refresh!
      requestor.update!(access_level: :admin)

      disbursement = create_disbursement(transfer_type: "repayment", repaid_ledger_item_id: expense.ledger_item.id, source_transaction_category_slug: "rent")
      disbursement.mark_rejected!(create(:user, :make_admin))

      expect(expense.reload.category.slug).to eq("venue")
      expect(expense.category_mapping).to be_manual
      expect(pending.reload.category).to be_nil
    end

    it "syncs a category someone sets on the expense afterward to the transfer" do
      disbursement = create_disbursement(transfer_type: "repayment", repaid_ledger_item_id: expense.ledger_item.id)

      Repayment::Chain.set_category!(expense.reload, slug: "venue")

      expect(categories(disbursement)).to eq(["venue", "venue"])
      expect(disbursement.reload.source_transaction_category.slug).to eq("venue")
      expect(disbursement.destination_transaction_category.slug).to eq("venue")
    end

    it "can repay an expense again after the first repayment is rejected" do
      create_disbursement(transfer_type: "repayment", repaid_ledger_item_id: expense.ledger_item.id).mark_rejected!(create(:user, :make_admin))

      disbursement = create_disbursement(transfer_type: "repayment", repaid_ledger_item_id: expense.ledger_item.id)

      expect(disbursement.repaid_ledger_item).to eq(expense.ledger_item)
      expect(categories(disbursement)).to eq(["food-fun", "food-fun"])
    end

    it "keeps the repayment when the expense grows afterward, leaving the difference unrepaid" do
      disbursement = create_disbursement(transfer_type: "repayment", repaid_ledger_item_id: expense.ledger_item.id)
      repayment = disbursement.repayment

      # e.g. a tip settling on top of a card charge
      expense.update!(amount_cents: -120_00)
      expense_item = expense.ledger_item.reload

      expect(expense_item.amount_cents).to eq(-120_00)
      expect(repayment.reload).to be_valid
      expect(repayment.amount_cents + expense_item.amount_cents).to eq(-20_00)

      # The other $20 can be repaid, but no more.
      expect(expense_item.unrepaid_cents).to eq(20_00)
      expect {
        create_disbursement(amount: "20.01", transfer_type: "repayment", repaid_ledger_item_id: expense_item.id)
      }.to raise_error(ActiveRecord::RecordInvalid, /\$20\.00 left to repay/)
      rest = create_disbursement(amount: "20.00", transfer_type: "repayment", repaid_ledger_item_id: expense_item.id)
      expect(categories(rest)).to eq(["food-fun", "food-fun"])
      expect(expense_item.unrepaid_cents).to eq(0)
    end

    it "leaves nothing to repay when the expense shrinks below what was repaid" do
      create_disbursement(transfer_type: "repayment", repaid_ledger_item_id: expense.ledger_item.id)

      # e.g. a pending charge settling for less
      expense.update!(amount_cents: -80_00)
      expense_item = expense.ledger_item.reload

      expect(expense_item.unrepaid_cents).to eq(0)
      expect(Repayment.unrepaid_cents_by_item([expense_item])).to eq(expense_item.id => 0)
      expect(Repayment.unrepaid_ledger_items(destination_event)).not_to include(expense_item)
    end

    it "leaves an automatic category automatic" do
      expect(expense.category_mapping).to be_automatic

      create_disbursement(transfer_type: "repayment", repaid_ledger_item_id: expense.ledger_item.id)

      expect(expense.reload.category_mapping).to be_automatic
      expect(expense.category.slug).to eq("food-fun")
    end

    it "leaves a manual category, and its mapping, alone" do
      TransactionCategoryService.new(model: expense).set!(slug: "venue", assignment_strategy: "manual")

      disbursement = create_disbursement(transfer_type: "repayment", repaid_ledger_item_id: expense.ledger_item.id)

      expect(expense.reload.category_mapping).to be_manual
      expect(expense.category.slug).to eq("venue")
      expect(categories(disbursement)).to eq(["venue", "venue"])
    end

    it "leaves an uncategorized expense, and the transfer, uncategorized" do
      uncategorized = create(:canonical_transaction, event: destination_event, amount_cents: -100_00)
      disbursement = create_disbursement(transfer_type: "repayment", repaid_ledger_item_id: uncategorized.ledger_item.id)

      expect(uncategorized.reload.category).to be_nil
      expect(categories(disbursement)).to eq([nil, nil])
    end

    it "still restores an expense repaid under the old Repayment category when the repayment is rejected" do
      disbursement = create_disbursement(transfer_type: "repayment", repaid_ledger_item_id: expense.ledger_item.id)
      disbursement.repayment.update!(previous_categories: { "CanonicalTransaction:#{expense.id}" => { "slug" => "food-fun", "assignment_strategy" => "automatic" } })
      TransactionCategoryService.new(model: expense.reload).set!(slug: Repayment::CATEGORY_SLUG, assignment_strategy: "manual")

      disbursement.mark_rejected!(create(:user, :make_admin))

      expect(expense.reload.category.slug).to eq("food-fun")
      expect(expense.category_mapping).to be_automatic
    end

    it "leaves an expense already under the old Repayment category alone when the repayment is rejected" do
      TransactionCategoryService.new(model: expense).set!(slug: Repayment::CATEGORY_SLUG, assignment_strategy: "manual")
      disbursement = create_disbursement(transfer_type: "repayment", repaid_ledger_item_id: expense.ledger_item.id)

      disbursement.mark_rejected!(create(:user, :make_admin))

      expect(expense.reload.category.slug).to eq(Repayment::CATEGORY_SLUG)
      expect(expense.category_mapping).to be_manual
    end

    it "allows the original organization to repay a deposited outgoing repayment transfer to fix a mistake, keeping all 5 transactions in sync" do
      create(:canonical_transaction, event: destination_event, amount_cents: 200_00)
      create(:organizer_position, event: destination_event, user: requestor)

      first = create_disbursement(transfer_type: "repayment", repaid_ledger_item_id: expense.ledger_item.id)
      first.update_columns(aasm_state: "deposited")
      outgoing_item = first.outgoing_disbursement.ledger_item

      reversal = create_disbursement(
        source_event_id: destination_event.id,
        destination_event_id: source_event.id,
        transfer_type: "repayment",
        repaid_ledger_item_id: outgoing_item.id
      )

      expect(reversal.repaid_ledger_item).to eq(outgoing_item)
      expect(categories(reversal)).to eq(["food-fun", "food-fun"])

      Repayment::Chain.set_category!(expense.reload, slug: "venue")

      expect(expense.reload.category.slug).to eq("venue")
      expect(categories(first.reload)).to eq(["venue", "venue"])
      expect(categories(reversal.reload)).to eq(["venue", "venue"])
      expect(first.source_transaction_category.slug).to eq("venue")
      expect(first.destination_transaction_category.slug).to eq("venue")
      expect(reversal.source_transaction_category.slug).to eq("venue")
      expect(reversal.destination_transaction_category.slug).to eq("venue")
    end
  end
end
