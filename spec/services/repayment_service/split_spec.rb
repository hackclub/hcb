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
    create(:organizer_position, user:, event:, role: :reader)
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

  it "undoes the transfer and sends a repayment of each expense, for review together" do
    result = split

    expect(result.original_disbursement).to eq(transfer)
    reversal = result.reversal
    expect(reversal).to have_attributes(source_event: event, destination_event: sender, amount: 150_00, transfer_type: "transfer", should_charge_fee: false, name: "Reversing Covering supplies", requested_by: user)
    expect(reversal.source_transaction_category.slug).to eq("internal-transfer")

    expect(result.repayments.map { |d| [d.source_event, d.destination_event, d.amount, d.repaid_ledger_item, d.source_transaction_category.slug, d.should_charge_fee] }).to contain_exactly(
      [sender, event, 100_00, pizza.ledger_item, "food-fun", false],
      [sender, event, 50_00, hall.ledger_item, "venue", false]
    )
    expect(result.disbursements).to all(be_reviewing)
  end

  it "goes ahead when the recipient has already spent the transfer, since together they move nothing" do
    expect(event.balance_available_v2_cents).to be < 150_00
    expect(sender.balance_available_v2_cents).to be < 150_00
    before = [event, sender].map(&:balance_available_v2_cents)

    split

    # Fronted on both sides, so pending, each organization nets out where it was.
    expect([event.reload, sender.reload].map(&:balance_available_v2_cents)).to eq(before)
  end

  it "needs the amounts to add up to the transfer" do
    expect { split({ pizza => "100.00", hall => "40.00" }) }.to raise_error(described_class::UserError, /add up to \$140\.00, but the transfer was \$150\.00/)
    expect(Disbursement.where.not(repayment_split_id: nil)).to be_empty
  end

  it "can't repay more than what's left on an expense" do
    expect { split({ pizza => "60.00", hall => "90.00" }) }.to raise_error(described_class::UserError, "Repay between $0.01 and the $80.00 left to repay on HALL.")
  end

  it "needs at least two expenses" do
    expect { split({ pizza => "150.00" }) }.to raise_error(described_class::UserError, /at least two/)
  end

  it "isn't open to someone who's only a reader of each organization" do
    reader = create(:user)
    create(:organizer_position, user: reader, event:, role: :reader)
    create(:organizer_position, user: reader, event: sender, role: :reader)

    expect { split(by: reader) }.to raise_error(described_class::UserError, /Only a transfer/)
  end

  it "won't split a transfer twice, or mark it as a repayment once it's being split" do
    split

    expect(Repayment.unused_repaying_ledger_items(event, user)).not_to include(income.ledger_item)
    expect(Repayment.markable?(income.ledger_item.reload, user)).to be(false)
    expect { split }.to raise_error(described_class::UserError, /Only a transfer/)
  end

  describe "review" do
    let(:admin) { create(:governance_admin_transfer_limit).user }
    let!(:result) { split }

    it "approves all of the transfers when one is approved" do
      result.repayments.first.approve_by_admin(admin)

      expect(result.disbursements.reload).to all(be_pending)
      expect(result.disbursements.map(&:fulfilled_by)).to all(eq(admin))
    end

    it "rejects all of the transfers when one is rejected, so the transfer can be split again" do
      result.reversal.mark_rejected!(admin)

      expect(result.disbursements.reload).to all(be_rejected)
      expect(result.reload).to be_canceled
      expect(pizza.ledger_item.reload.unrepaid_cents).to eq(100_00)

      expect { split }.to change(Repayment::Split, :count).by(1)
    end

    it "won't reject one once some have been sent" do
      result.repayments.first.approve_by_admin(admin)
      result.reversal.update_columns(aasm_state: "in_transit")

      expect { result.repayments.last.reload.mark_rejected!(admin) }.to raise_error(ArgumentError, /rejected together/)
      expect(result.disbursements.reload.map(&:aasm_state)).to contain_exactly("in_transit", "pending", "pending")
    end
  end
end
