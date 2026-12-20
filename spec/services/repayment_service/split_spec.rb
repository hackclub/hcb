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
    before = [event, sender].map(&:balance_available_v2_cents)

    result = split({ pizza => "100.00" })

    expect(result.reversal).to have_attributes(source_event: event, destination_event: sender, amount: 150_00, transfer_type: "transfer", should_charge_fee: false)
    expect(result.repayments.sole).to have_attributes(source_event: sender, destination_event: event, amount: 100_00, repaid_ledger_item: pizza.ledger_item, should_charge_fee: false)
    expect(result.remainder).to have_attributes(source_event: sender, destination_event: event, amount: 50_00, transfer_type: "transfer", should_charge_fee: false, name: "Covering supplies")
    expect(result.remainder.source_transaction_category.slug).to eq("internal-transfer")
    expect(result.disbursements.reload).to all(be_pending)
    expect([event.reload, sender.reload].map(&:balance_available_v2_cents)).to eq(before)
  end

  it "re-sends any leftover amount across multiple expenses too" do
    result = split({ pizza => "80.00", hall => "40.00" })

    expect(result.repayments.map(&:amount)).to contain_exactly(80_00, 40_00)
    expect(result.remainder).to have_attributes(amount: 30_00, transfer_type: "transfer", should_charge_fee: false)
  end

  it "keeps a fee-bearing original transfer fee-bearing without charging a fee on the new transfers" do
    transfer.update_columns(should_charge_fee: true)

    result = split({ pizza => "100.00" })

    expect(transfer.reload.should_charge_fee).to be(true)
    expect(result.disbursements.map(&:should_charge_fee)).to all(be(false))
  end

  it "goes ahead when the recipient has already spent the transfer, since together they move nothing" do
    expect(event.balance_available_v2_cents).to be < 150_00
    expect(sender.balance_available_v2_cents).to be < 150_00
    before = [event, sender].map(&:balance_available_v2_cents)

    split

    # Fronted on both sides, so pending, each organization nets out where it was.
    expect([event.reload, sender.reload].map(&:balance_available_v2_cents)).to eq(before)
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
    expect { split }.to raise_error(described_class::UserError, /Only a transfer/)
  end
end
