# frozen_string_literal: true

require "rails_helper"

RSpec.describe RepaymentService::Split do
  let(:sender) { create(:event, :with_positive_balance) }
  let(:event) { create(:event) }
  let(:user) { create(:user) }
  let(:transfer) { create(:disbursement, :deposited, source_event: sender, event:, amount: 100_00, name: "Supplies") }
  let(:income) { on_transfer_side(create(:canonical_transaction, event:, amount_cents: 100_00), transfer.incoming_disbursement) }
  let(:pizza) { create(:canonical_transaction, event:, amount_cents: -60_00, memo: "Pizza", category_slug: "food-fun") }
  let(:tape) { create(:canonical_transaction, event:, amount_cents: -40_00, memo: "Tape") }

  before do
    on_transfer_side(create(:canonical_transaction, event: sender, amount_cents: -100_00), transfer.outgoing_disbursement)
    create(:organizer_position, user:, event:, role: :member)
  end

  def on_transfer_side(transaction, side)
    transaction.ledger_item.update_columns(linked_object_type: side.class.polymorphic_name, linked_object_id: side.id)
    transaction
  end

  def split(*expenses, by: user)
    described_class.new(ledger_item: income.ledger_item.reload, repaid_ledger_item_hashids: expenses.map { |e| e.ledger_item.reload.hashid }, created_by: by).run
  end

  it "requests a reversal and a repayment transfer per expense, without changing either balance" do
    income; pizza; tape
    balances = -> { [sender, event].map { |e| Event.find(e.id).balance_available_v2_cents } }
    before = balances.call

    reversal, *repayments = split(pizza, tape)

    expect(reversal).to have_attributes(source_event: event, destination_event: sender, amount: 100_00, transfer_type: "transfer", name: "Reversing: Supplies", repayment_split_of: transfer)
    expect(repayments.map { |d| [d.source_event, d.destination_event, d.amount, d.transfer_type, d.should_charge_fee] })
      .to contain_exactly([sender, event, 60_00, "repayment", false], [sender, event, 40_00, "repayment", false])
    expect(repayments.map(&:repaid_ledger_item)).to contain_exactly(pizza.ledger_item, tape.ledger_item)
    expect(repayments.find { |d| d.amount == 60_00 }.destination_transaction_category.slug).to eq("food-fun")
    expect([reversal, *repayments]).to all(be_reviewing)
    expect(balances.call).to eq(before)
  end

  it "goes through even when the recipient has spent the money" do
    income; pizza; tape
    expect(event.balance_available_v2_cents).to be <= 0 # $100 in, $100 of expenses

    expect { split(pizza, tape) }.to change(Disbursement, :count).by(3)
  end

  it "won't split a transfer twice, until the first set is rejected" do
    transfers = split(pizza, tape)

    expect(Repayment.splittable?(income.ledger_item.reload, user)).to be(false)
    expect { split(pizza, tape) }.to raise_error(described_class::UserError)

    transfers.first.reject_group!(user)

    expect(transfers.map { |d| d.reload.aasm_state }).to all(eq("rejected"))
    expect(Repayment.splittable?(income.ledger_item.reload, user)).to be(true)
  end

  it "doesn't offer the reversal as a repayment in turn" do
    reversal, = split(pizza, tape)
    reversal.update_columns(aasm_state: "deposited")
    back = on_transfer_side(create(:canonical_transaction, event: sender, amount_cents: 100_00), reversal.incoming_disbursement)
    create(:organizer_position, user:, event: sender, role: :manager)

    expect(Repayment.repaying_ledger_items(sender, user)).not_to include(back.ledger_item)
  end

  it "needs the expenses to add up to the transfer" do
    other = create(:canonical_transaction, event:, amount_cents: -50_00)

    expect { split(pizza, other) }.to raise_error(described_class::UserError, /must add up to the transfer amount/)
    expect(Disbursement.where.not(repayment_split_of_id: nil)).to be_empty
  end

  it "won't split for an expense that isn't the recipient's" do
    elsewhere = create(:canonical_transaction, event: create(:event), amount_cents: -40_00)

    expect { split(pizza, elsewhere) }.to raise_error(described_class::UserError)
  end

  it "won't split money in that isn't a transfer" do
    check = create(:canonical_transaction, event:, amount_cents: 100_00)

    expect {
      described_class.new(ledger_item: check.ledger_item, repaid_ledger_item_hashids: [pizza, tape].map { |e| e.ledger_item.hashid }, created_by: user).run
    }.to raise_error(described_class::UserError)
  end

  it "is for members of either organization who can see the recipient's ledger" do
    income
    event.update_columns(is_public: false)
    sender_member = create(:user)
    create(:organizer_position, user: sender_member, event: sender, role: :member)
    outsider = create(:user)

    expect { split(pizza, tape, by: outsider) }.to raise_error(described_class::UserError)
    expect { split(pizza, tape, by: sender_member) }.to raise_error(described_class::UserError) # can't see the recipient's ledger

    create(:organizer_position, user: sender_member, event:, role: :reader)
    expect(split(pizza, tape, by: sender_member).size).to eq(3)
  end

  describe "review" do
    let(:admin) { create(:user, :make_admin) }

    it "approves the whole set together" do
      transfers = split(pizza, tape)
      allow_any_instance_of(GovernanceService::Admin::Transfer::Approval).to receive(:ensure_may_approve!)

      transfers.last.approve_group_by_admin(admin)

      expect(transfers.map { |d| d.reload.aasm_state }).to all(eq("pending"))
    end

    it "approves none of the set when one can't be approved" do
      transfers = split(pizza, tape)
      calls = 0
      allow_any_instance_of(GovernanceService::Admin::Transfer::Approval).to receive(:ensure_may_approve!) { raise ArgumentError, "over your limit" if (calls += 1) == 3 }

      expect { transfers.first.approve_group_by_admin(admin) }.to raise_error(ArgumentError)
      expect(transfers.map { |d| d.reload.aasm_state }).to all(eq("reviewing"))
    end

    it "leaves an ordinary transfer's review to itself" do
      other = create(:disbursement, source_event: sender, event:, amount: 5_00)

      expect(other.review_group).to contain_exactly(other)
      expect(transfer.review_group).to contain_exactly(transfer)
    end
  end
end
