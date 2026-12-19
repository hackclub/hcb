# frozen_string_literal: true

require "rails_helper"

# A split's transfers move money only together: the reversal never goes out
# without the repayments, or the other way around.
RSpec.describe Repayment::Split do
  let(:event) { create(:event) }
  let(:sender) { create(:event) }
  let(:user) { create(:user) }
  let(:admin) { create(:governance_admin_transfer_limit).user }
  let(:transfer) { create(:disbursement, :deposited, source_event: sender, event:, amount: 150_00) }
  let!(:income) do
    create(:canonical_transaction, event:, amount_cents: 150_00).tap do |ct|
      ct.ledger_item.update_columns(linked_object_type: "Disbursement::Incoming", linked_object_id: transfer.id)
    end
  end
  let!(:pizza) { create(:canonical_transaction, event:, amount_cents: -100_00, memo: "Pizza") }
  let!(:hall) { create(:canonical_transaction, event:, amount_cents: -80_00, memo: "Hall") }

  before { create(:organizer_position, user:, event:, role: :member) }

  def split!
    RepaymentService::Split.new(
      ledger_item: income.ledger_item.reload,
      amounts_by_hashid: { pizza.ledger_item.reload.hashid => "100.00", hall.ledger_item.reload.hashid => "50.00" },
      created_by: user
    ).run
  end

  let!(:split) { split! }

  def states = split.disbursements.reload.map(&:aasm_state)

  describe "approving" do
    it "approves all of the transfers when any one of them is approved" do
      split.reversal.approve_by_admin(admin)

      expect(states).to all(eq("pending"))
      expect(split.disbursements.map(&:fulfilled_by)).to all(eq(admin))
    end

    it "approves none of them when one fails partway" do
      last = split.disbursements.max_by(&:id)
      allow_any_instance_of(Disbursement).to receive(:approve_without_split).and_wrap_original do |original, *args|
        raise ArgumentError, "over the approver's limit" if original.receiver.id == last.id

        original.call(*args)
      end

      expect { split.repayments.first.approve_by_admin(admin) }.to raise_error(ArgumentError, "over the approver's limit")
      expect(states).to all(eq("reviewing"))
    end

    it "approves none of them when one is no longer awaiting review" do
      split.repayments.last.update_columns(aasm_state: "rejected")

      expect { split.reversal.approve_by_admin(admin) }.to raise_error(ArgumentError, /no longer awaiting review/)
      expect(states).to contain_exactly("reviewing", "reviewing", "rejected")
    end

    it "won't approve a canceled split" do
      split.update!(canceled_at: Time.current)

      expect { split.reversal.approve_by_admin(admin) }.to raise_error(ArgumentError, /canceled/)
      expect(states).to all(eq("reviewing"))
    end
  end

  describe "rejecting" do
    it "rejects all of the transfers when any one of them is rejected, and cancels the split" do
      split.repayments.first.mark_rejected!(admin)

      expect(states).to all(eq("rejected"))
      expect(split.reload).to be_canceled
    end

    it "rejects them all when the requester cancels one, with nobody recorded" do
      split.reversal.mark_rejected!

      expect(states).to all(eq("rejected"))
      expect(split.reload).to be_canceled
    end

    it "leaves both organizations' balances where they were" do
      before = [event, sender].map { |e| e.reload.balance_available_v2_cents }

      split.reversal.mark_rejected!(admin)

      expect([event, sender].map { |e| e.reload.balance_available_v2_cents }).to eq(before)
      expect(pizza.ledger_item.reload.unrepaid_cents).to eq(100_00)
      expect(hall.ledger_item.reload.unrepaid_cents).to eq(80_00)
    end

    it "lets the transfer be split again once it's canceled" do
      split.reversal.mark_rejected!(admin)

      expect { split! }.to change(described_class.active, :count).from(0).to(1)
    end

    it "won't reject one once some have been sent" do
      split.reversal.approve_by_admin(admin)
      split.reversal.update_columns(aasm_state: "in_transit")

      expect { split.repayments.last.reload.mark_rejected!(admin) }.to raise_error(ArgumentError, /rejected together/)
      expect(states).to contain_exactly("in_transit", "pending", "pending")
      expect(split.reload).not_to be_canceled
    end
  end
end
