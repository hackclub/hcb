# frozen_string_literal: true

require "rails_helper"

RSpec.describe RepaymentService::Split do
  let(:event) { create(:event) }
  let(:sender) { create(:event) }
  let(:user) { create(:user) }
  let(:transfer) { create(:disbursement, :deposited, source_event: sender, event:, amount: 150_00, name: "Covering supplies") }
  let!(:income) { on_transfer_side(create(:canonical_transaction, event:, amount_cents: 150_00, category_slug: "internal-transfer"), transfer.incoming_disbursement) }
  let!(:outgoing) { on_transfer_side(create(:canonical_transaction, event: sender, amount_cents: -150_00, category_slug: "internal-transfer"), transfer.outgoing_disbursement) }
  let!(:pizza) { create(:canonical_transaction, event:, amount_cents: -100_00, memo: "Pizza", category_slug: "food-fun") }
  let!(:hall) { create(:canonical_transaction, event:, amount_cents: -80_00, memo: "Hall", category_slug: "venue") }

  before do
    create(:organizer_position, user:, event: sender, role: :member)
    create(:organizer_position, user:, event:, role: :member)
  end

  def on_transfer_side(transaction, side)
    transaction.ledger_item.update_columns(linked_object_type: side.class.polymorphic_name, linked_object_id: side.id)
    transaction
  end

  # Read from fresh records: Event memoizes its balance, and reload keeps the memo.
  def balances = [event, sender].map { |organization| Event.find(organization.id).balance_available_v2_cents }

  def nothing_created
    [Repayment::Split, Disbursement, Repayment, CanonicalPendingTransaction, Ledger::Item].map(&:count)
  end

  def split(amounts = { pizza => "100.00", hall => "50.00" }, by: user)
    described_class.new(
      ledger_item: income.ledger_item.reload,
      amounts_by_hashid: amounts.to_h { |transaction, amount| [transaction.ledger_item.reload.hashid, amount] },
      created_by: by
    ).run
  end

  it "undoes the transfer and auto-approves a repayment of each expense" do
    result = split

    expect(result.original_disbursement).to eq(transfer)
    reversal = result.reversal
    expect(reversal).to have_attributes(source_event: event, destination_event: sender, amount: 150_00, transfer_type: "transfer", should_charge_fee: false, name: "Reversing Covering supplies", requested_by: user, fulfilled_by: user)
    expect(reversal.source_transaction_category.slug).to eq("internal-transfer")
    expect(result.remainder).to be_nil

    expect(result.repayments.map { |d| [d.source_event, d.destination_event, d.amount, d.repaid_ledger_item, d.source_transaction_category.slug, d.should_charge_fee] }).to contain_exactly(
      [sender, event, 100_00, pizza.ledger_item, "food-fun", false],
      [sender, event, 50_00, hall.ledger_item, "venue", false]
    )
    expect(result.disbursements.reload).to all(be_pending)
  end

  it "re-sends any leftover amount as a plain internal transfer for a partial transfer split" do
    before = balances

    result = split({ pizza => "100.00" })

    expect(result.reversal).to have_attributes(source_event: event, destination_event: sender, amount: 150_00, transfer_type: "transfer", should_charge_fee: false)
    expect(result.repayments.sole).to have_attributes(source_event: sender, destination_event: event, amount: 100_00, repaid_ledger_item: pizza.ledger_item, should_charge_fee: false)
    expect(result.remainder).to have_attributes(source_event: sender, destination_event: event, amount: 50_00, transfer_type: "transfer", should_charge_fee: false, name: "Covering supplies")
    expect(result.remainder.source_transaction_category.slug).to eq("internal-transfer")
    expect(result.disbursements.reload).to all(be_pending)
    expect(balances).to eq(before)
  end

  it "re-sends any leftover amount across multiple expenses too" do
    result = split({ pizza => "80.00", hall => "40.00" })

    expect(result.repayments.map(&:amount)).to contain_exactly(80_00, 40_00)
    expect(result.remainder).to have_attributes(amount: 30_00, transfer_type: "transfer", should_charge_fee: false)
  end

  describe "a transfer that can't be redone as plain transfers and repayments" do
    let!(:big) { create(:canonical_transaction, event:, amount_cents: -200_00, memo: "Venue") }

    def refuses_to_split_but_can_be_marked
      before = nothing_created

      expect(Repayment.splittable_transfer?(income.ledger_item.reload)).to be(false)
      expect { split({ pizza => "100.00" }) }.to raise_error(described_class::UserError, /can only be marked as repaying one expense for its full amount/)
      expect(nothing_created).to eq(before)

      # Still offered for one expense it fits in whole, and linked in place.
      expect(Repayment.markable?(income.ledger_item.reload, user)).to be(true)
      RepaymentService::Mark.new(ledger_item: income.ledger_item.reload, other_ledger_item_hashid: big.ledger_item.reload.hashid, created_by: user).run
      expect(big.ledger_item.reload.unrepaid_cents).to eq(50_00)
      expect(nothing_created.first(2)).to eq(before.first(2))
    end

    it "won't split a payment, which can still be marked in place" do
      transfer.update_columns(transfer_type: "payment")

      refuses_to_split_but_can_be_marked
    end

    it "won't split a transfer a fee was charged on, which can still be marked in place" do
      transfer.update_columns(should_charge_fee: true)

      refuses_to_split_but_can_be_marked
    end
  end

  it "goes ahead when the recipient has already spent the transfer, since together they move nothing" do
    before = balances
    expect(before).to all(be < 150_00)

    split

    # Fronted on both sides, so pending, each organization nets out where it was.
    expect(balances).to eq(before)
  end

  describe "balances" do
    # A pending transaction counts toward a balance once it has a ledger item
    # and that item is mapped onto a ledger.
    it "never puts either organization's balance above where it started, at any step of registering the ledger items" do
      before = balances
      steps = []
      allow_any_instance_of(Ledger::Item).to receive(:map!).and_wrap_original do |original, *args|
        original.call(*args).tap { steps << balances }
      end

      result = split({ pizza => "100.00", hall => "30.00" })

      expect(steps.size).to be >= result.disbursements.size * 2
      # Partway through, a balance was lower: the steps really were observed.
      expect(steps.uniq.size).to be > 1
      expect(steps.map(&:first)).to all(be <= before.first)
      expect(steps.map(&:last)).to all(be <= before.last)
      expect(steps.last).to eq(before)
      expect(balances).to eq(before)
    end

    it "commits every ledger item complete: mapped once, linked to its transfer, and settled, with nothing left for after" do
      outside = ActiveRecord::Base.connection.open_transactions
      depths = []
      allow_any_instance_of(Ledger::Item).to receive(:map!).and_wrap_original do |original, *args|
        depths << ActiveRecord::Base.connection.open_transactions
        original.call(*args)
      end
      # What the items look like in the database before the transaction commits.
      items = -> { Ledger::Item.where(linked_object_type: ["Disbursement::Outgoing", "Disbursement::Incoming"]).where.not(id: [income, outgoing].map { |original| original.ledger_item.id }).order(:id) }
      state = -> { items.call.map { |item| [item.id, item.linked_object_type, item.linked_object_id, item.status, item.amount_cents, item.cpt_count, item.primary_ledger&.id] } }
      at_commit = nil
      allow_any_instance_of(described_class).to receive(:assign_ledger_items!).and_wrap_original do |original, *args|
        original.call(*args)
        expect(ActiveRecord::Base.connection.open_transactions).to be > outside
        at_commit = state.call
      end

      result = split({ pizza => "100.00" })

      # One mapping per item, all before the commit.
      expect(depths.size).to eq(6)
      expect(depths).to all(be > outside)

      sides = result.disbursements.order(:id).flat_map { |d| [d.outgoing_disbursement, d.incoming_disbursement] }
      expect(at_commit.size).to eq(6)
      expect(at_commit).to match_array(sides.map do |side|
        transfer = side.disbursement
        outgoing = side.is_a?(Disbursement::Outgoing)
        [side.ledger_item.id, side.class.name, transfer.id, "settled", outgoing ? -transfer.amount : transfer.amount, 1, (outgoing ? transfer.source_event : transfer.destination_event).ledger.id]
      end)
      # The hooks that follow the commit changed nothing.
      expect(state.call).to eq(at_commit)
    end

    it "leaves both organizations where they were while pending, in transit, and once deposited" do
      before = balances
      result = split({ pizza => "100.00" })
      members = result.disbursements.order(:id).to_a
      expect(balances).to eq(before)

      allow(ColumnService).to receive(:post)
      DisbursementService::Nightly.new.run
      expect(members.each(&:reload)).to all(be_in_transit)
      expect(balances).to eq(before)

      members.each do |member|
        { member.outgoing_disbursement => [member.source_event, -member.amount], member.incoming_disbursement => [member.destination_event, member.amount] }.each do |side, (organization, amount_cents)|
          item = side.ledger_item
          settled = create(:canonical_transaction, event: organization, amount_cents:, ledger_item: item)
          create(:canonical_pending_settled_mapping, canonical_pending_transaction: item.canonical_pending_transactions.sole, canonical_transaction: settled)
          item.refresh!
          # Each side settles on its own, and neither balance moves when it does.
          expect(balances).to eq(before)
        end
        member.mark_deposited!
      end

      expect(balances).to eq(before)
      expect(pizza.ledger_item.reload.unrepaid_cents).to eq(0)
      expect(hall.ledger_item.reload.unrepaid_cents).to eq(80_00)
      expect(Repayment.unused_repaying_ledger_items(event, user)).not_to include(income.ledger_item)
    end
  end

  describe "when something fails partway" do
    it "creates nothing when a later transfer can't be created" do
      before = nothing_created
      calls = 0
      allow(DisbursementService::Create).to receive(:new).and_wrap_original do |original, **options|
        original.call(**options).tap do |service|
          allow(service).to receive(:run).and_raise(DisbursementService::Create::UserError, "That one can't be sent.") if (calls += 1) == 3
        end
      end

      expect { split }.to raise_error(described_class::UserError, "That one can't be sent.")
      expect(calls).to eq(3)
      expect(nothing_created).to eq(before)
      expect([pizza, hall].map { |expense| expense.ledger_item.reload.unrepaid_cents }).to eq([100_00, 80_00])
      expect(balances).to eq([-30_00, -150_00])
    end

    it "creates nothing when a ledger item can't be registered" do
      before = nothing_created
      calls = 0
      allow_any_instance_of(CanonicalPendingTransaction).to receive(:assign_ledger_item!).and_wrap_original do |original, **options|
        raise "The ledger is unavailable." if (calls += 1) == 4

        original.call(**options)
      end

      expect { split }.to raise_error(RuntimeError, "The ledger is unavailable.")
      expect(nothing_created).to eq(before)
      expect(balances).to eq([-30_00, -150_00])
    end

    it "reports a validation failure in plain words" do
      sender.update!(financially_frozen: true)

      expect { split }.to raise_error(described_class::UserError, "This transfer can't be created, #{sender.name} is currently frozen.")
    end
  end

  describe "organizations that can't send transfers" do
    it "refuses when the sender is frozen" do
      sender.update!(financially_frozen: true)
      before = nothing_created

      expect { split }.to raise_error(described_class::UserError, /#{Regexp.escape(sender.name)} is currently frozen/)
      expect(nothing_created).to eq(before)
    end

    it "refuses when the recipient is frozen, since it sends the transfer back" do
      event.update!(financially_frozen: true)
      before = nothing_created

      expect { split }.to raise_error(described_class::UserError, /#{Regexp.escape(event.name)} is currently frozen/)
      expect(nothing_created).to eq(before)
    end

    it "refuses when either organization is in demo mode" do
      before = nothing_created

      sender.update!(demo_mode: true)
      expect { split }.to raise_error(described_class::UserError, /demo/)
      sender.update!(demo_mode: false)
      event.update!(demo_mode: true)
      expect { split }.to raise_error(described_class::UserError, /demo/)

      expect(nothing_created).to eq(before)
    end
  end

  describe "the number of expenses" do
    def amounts_for(count) = Array.new(count) { |i| ["expense#{i}", "1.00"] }.to_h

    def split_keys(amounts_by_hashid)
      described_class.new(ledger_item: income.ledger_item.reload, amounts_by_hashid:, created_by: user).run
    end

    it "is capped" do
      expect { split_keys(amounts_for(described_class::MAX_EXPENSES + 1)) }.to raise_error(described_class::UserError, "You can repay up to 15 expenses at a time.")
    end

    it "is checked before the expenses are looked up, however many are sent" do
      expect { split_keys(amounts_for(1_001)) }.to raise_error(described_class::UserError, "You can repay up to 15 expenses at a time.")
    end

    it "allows as many as the cap" do
      expenses = Array.new(described_class::MAX_EXPENSES) { create(:canonical_transaction, event:, amount_cents: -5_00) }

      result = split(expenses.index_with { "5.00" })

      expect(result.repayments.size).to eq(15)
      expect(result.remainder.amount).to eq(75_00)
    end
  end

  describe "expenses that can't be repaid" do
    it "refuses another organization's expense, money in, a fully repaid expense, and an unknown id" do
      elsewhere = create(:canonical_transaction, event: sender, amount_cents: -40_00)
      money_in = create(:canonical_transaction, event:, amount_cents: 40_00)
      repaid = create(:canonical_transaction, event:, amount_cents: -40_00)
      RepaymentService::Mark.new(ledger_item: money_in.ledger_item.reload, other_ledger_item_hashid: repaid.ledger_item.reload.hashid, created_by: user).run
      before = nothing_created

      [elsewhere, money_in, repaid].each do |transaction|
        expect { split({ pizza => "100.00", transaction => "10.00" }) }.to raise_error(described_class::UserError, "One or more of the picked expenses can no longer be repaid.")
      end
      expect do
        described_class.new(ledger_item: income.ledger_item.reload, amounts_by_hashid: { pizza.ledger_item.reload.hashid => "100.00", "nope" => "10.00" }, created_by: user).run
      end.to raise_error(described_class::UserError, "One or more of the picked expenses can no longer be repaid.")
      expect(nothing_created).to eq(before)
    end

    it "refuses an amount that fit when the page loaded but was repaid by someone else since" do
      other_money_in = create(:canonical_transaction, event:, amount_cents: 60_00)
      RepaymentService::Mark.new(ledger_item: other_money_in.ledger_item.reload, other_ledger_item_hashid: pizza.ledger_item.reload.hashid, created_by: user).run

      expect { split({ pizza => "100.00", hall => "50.00" }) }.to raise_error(described_class::UserError, "Repay between $0.01 and the $40.00 left to repay on PIZZA.")
    end
  end

  # Two requests can both get past the eligibility check before either takes
  # the locks. These run the competing request right after that check, as if
  # it had committed in between.
  describe "racing another request for the same transfer" do
    def after_the_eligibility_check(&competing_request)
      raced = false
      allow(Repayment).to receive(:unused_repaying_ledger_items).and_wrap_original do |original, *args|
        next original.call(*args) if raced

        raced = true
        Ledger::Item.where(id: original.call(*args).ids).tap(&competing_request)
      end
    end

    it "refuses a second split once the first holds the transfer" do
      after_the_eligibility_check { split({ hall => "50.00" }) }

      expect { split({ pizza => "100.00" }) }.to raise_error(described_class::UserError, "This transfer has already been split into repayments.")
      expect(Repayment::Split.sole.repayments.sole.repaid_ledger_item).to eq(hall.ledger_item)
      expect(Disbursement.where.not(repayment_split_id: nil).count).to eq(3)
    end

    it "refuses to split a transfer that was just marked as a repayment" do
      big = create(:canonical_transaction, event:, amount_cents: -200_00, memo: "Venue")
      after_the_eligibility_check do
        RepaymentService::Mark.new(ledger_item: income.ledger_item.reload, other_ledger_item_hashid: big.ledger_item.reload.hashid, created_by: user).run
      end

      expect { split({ pizza => "100.00" }) }.to raise_error(described_class::UserError, "This transfer has already been marked as a repayment.")
      expect(Repayment::Split.count).to eq(0)
      expect(Disbursement.where.not(repayment_split_id: nil)).to be_empty
    end

    it "falls back on the database when both get past the check under the locks" do
      Repayment::Split.create!(original_disbursement: transfer, requested_by: user)
      allow(Repayment::Split).to receive(:active).and_return(Repayment::Split.none)

      expect { split }.to raise_error(described_class::UserError, "This transfer has already been split into repayments.")
      expect(Disbursement.where.not(repayment_split_id: nil)).to be_empty
    end

    it "asks to try again, without calling it already split, when some other duplicate gets in the way partway" do
      before = nothing_created
      calls = 0
      allow(DisbursementService::Create).to receive(:new).and_wrap_original do |original, **options|
        original.call(**options).tap do |service|
          next unless (calls += 1) == 2

          allow(service).to receive(:run).and_raise(ActiveRecord::RecordNotUnique, 'duplicate key value violates unique constraint "index_transaction_categories_on_slug"')
        end
      end

      expect { split }.to raise_error(described_class::UserError, "Something changed while marking this as a repayment. Please try again.")
      expect(nothing_created).to eq(before)
    end
  end

  # A plain FOR UPDATE would deadlock with a transfer being made between the
  # two organizations (see DisbursementService::Create).
  it "locks both organizations in id order, in a mode that doesn't block foreign key checks" do
    locks = []
    callback = ->(*, payload) { locks << payload[:sql] if payload[:sql].match?(/FROM "events".* FOR /) }
    ActiveSupport::Notifications.subscribed(callback, "sql.active_record") { split }

    expect(locks.first).to end_with(%(ORDER BY "events"."id" ASC FOR NO KEY UPDATE))
    expect(locks).to all(end_with("FOR NO KEY UPDATE"))
  end

  it "asks to try again when it loses a deadlock to another transfer" do
    allow(Repayment::Split).to receive(:create!).and_raise(ActiveRecord::Deadlocked)

    expect { split }.to raise_error(described_class::UserError, "Something changed while marking this as a repayment. Please try again.")
    expect(Disbursement.where.not(repayment_split_id: nil)).to be_empty
  end

  it "won't allow amounts totaling more than the transfer" do
    expect { split({ pizza => "100.00", hall => "60.00" }) }.to raise_error(described_class::UserError, /add up to \$160\.00, which is more than the transfer's \$150\.00/)
    expect(Disbursement.where.not(repayment_split_id: nil)).to be_empty
  end

  it "can't repay more than what's left on an expense" do
    expect { split({ pizza => "60.00", hall => "90.00" }) }.to raise_error(described_class::UserError, "Repay between $0.01 and the $80.00 left to repay on HALL.")
  end

  it "won't split a single expense that matches the full transfer" do
    big = create(:canonical_transaction, event:, amount_cents: -200_00, memo: "Venue")

    expect { split({ big => "150.00" }) }.to raise_error(described_class::UserError, /at least two expenses, or less than the full transfer/)
  end

  it "requires membership in both organizations" do
    sender_only = create(:user)
    create(:organizer_position, user: sender_only, event: sender, role: :member)
    create(:organizer_position, user: sender_only, event:, role: :reader)

    receiver_only = create(:user)
    create(:organizer_position, user: receiver_only, event:, role: :member)

    expect { split(by: sender_only) }.to raise_error(described_class::UserError, /Only a transfer/)
    expect { split(by: receiver_only) }.to raise_error(described_class::UserError, /Only a transfer/)
  end

  it "allows a parent organization manager to split a transfer to a child organization" do
    event.update!(parent: sender)
    parent_manager = create(:user)
    create(:organizer_position, user: parent_manager, event: sender, role: :manager)

    expect { split(by: parent_manager) }.to change(Repayment::Split, :count).by(1)
  end

  it "won't split a transfer twice, or mark it as a repayment once it's split" do
    split

    expect(Repayment.unused_repaying_ledger_items(event, user)).not_to include(income.ledger_item)
    expect(Repayment.markable?(income.ledger_item.reload, user)).to be(false)
    expect { split }.to raise_error(described_class::UserError, "This transfer has already been split into repayments.")
  end
end
