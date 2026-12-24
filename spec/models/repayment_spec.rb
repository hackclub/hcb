# frozen_string_literal: true

require "rails_helper"

RSpec.describe Repayment, type: :model do
  let_it_be(:event) { create(:event) }
  let_it_be(:expense) { create(:canonical_transaction, event:, amount_cents: -100_00, memo: "Pizza", category_slug: "food-fun") }
  let_it_be(:income) { create(:canonical_transaction, event:, amount_cents: 100_00, memo: "Check from Sam") }
  let_it_be(:member) { create(:organizer_position, event:, role: :member).user }

  def repayment_by(income_ct, expense_ct = expense, amount_cents: income_ct.amount_cents)
    Repayment.new(repaying_ledger_item: income_ct.ledger_item.reload, repaid_ledger_item: expense_ct.ledger_item.reload, amount_cents:, created_by: member)
  end

  def repayment_by_transfer(expense_ct, disbursement, amount_cents: 100_00)
    Repayment.new(disbursement:, repaid_ledger_item: expense_ct.ledger_item, amount_cents:)
  end

  def category_of(ct)
    ct.reload.category_mapping&.category&.slug
  end

  describe "repaid by a ledger item" do
    it "is valid for money in of the same amount on the same ledger" do
      expect(repayment_by(income)).to be_valid
    end

    it "gives the income the expense's category" do
      repayment = repayment_by(income)
      repayment.save!
      repayment.apply_categories!

      expect(category_of(expense)).to eq("food-fun")
      expect(category_of(income)).to eq("food-fun")
    end

    it "repays part of an expense with smaller money in, each taking the expense's category" do
      first = create(:canonical_transaction, event:, amount_cents: 60_00)
      second = create(:canonical_transaction, event:, amount_cents: 40_00)

      repayment_by(first).tap(&:save!).apply_categories!
      expect(expense.ledger_item.unrepaid_cents).to eq(40_00)
      expect(category_of(expense)).to eq("food-fun")
      expect(category_of(first)).to eq("food-fun")

      repayment_by(second).tap(&:save!).apply_categories!
      expect(expense.ledger_item.unrepaid_cents).to eq(0)
      expect([category_of(expense), category_of(second)]).to eq(["food-fun", "food-fun"])

      Repayment::Chain.set_category!(first.reload, slug: "venue")
      expect([expense, first, second].map { |ct| category_of(ct) }).to all(eq("venue"))
    end

    it "rejects money in worth more than what's left to repay" do
      repayment_by(create(:canonical_transaction, event:, amount_cents: 60_00)).save!
      larger = create(:canonical_transaction, event:, amount_cents: 50_00)

      repayment = repayment_by(larger)

      expect(repayment).not_to be_valid
      expect(repayment.errors[:amount_cents]).to include("can't be more than the $40.00 left to repay on the transaction")
    end

    it "repays the money in's whole amount" do
      repayment = repayment_by(income, amount_cents: 50_00)

      expect(repayment).not_to be_valid
      expect(repayment.errors[:amount_cents]).to include("must match the amount of the repaying transaction")
    end

    it "rejects money in on another organization's ledger" do
      elsewhere = create(:canonical_transaction, event: create(:event), amount_cents: 100_00)

      repayment = repayment_by(elsewhere)

      expect(repayment).not_to be_valid
      expect(repayment.errors[:repaying_ledger_item]).to be_present
    end

    it "accepts a check deposit" do
      income.ledger_item.update_columns(linked_object_type: "CheckDeposit", linked_object_id: 1)

      expect(repayment_by(income)).to be_valid
    end

    it "rejects revenue, refunds and fee credits" do
      %w[Donation Invoice CardCharge BankFee AchTransfer].each do |type|
        revenue = create(:canonical_transaction, event:, amount_cents: 100_00)
        revenue.ledger_item.update_columns(linked_object_type: type, linked_object_id: 1)

        repayment = repayment_by(revenue)

        expect(repayment).not_to be_valid
        expect(repayment.errors[:repaying_ledger_item]).to be_present
      end
    end

    it "rejects money in that already repaid another expense" do
      repayment_by(income).save!
      other_expense = create(:canonical_transaction, event:, amount_cents: -100_00)

      repayment = repayment_by(income, other_expense)

      expect(repayment).not_to be_valid
      expect(repayment.errors[:repaying_ledger_item]).to include("has already been marked as a repayment")
    end

    it "rejects an expense that's already been repaid" do
      repayment_by(income).save!
      other_income = create(:canonical_transaction, event:, amount_cents: 100_00)

      repayment = repayment_by(other_income)

      expect(repayment).not_to be_valid
      expect(repayment.errors[:repaid_ledger_item]).to include("has already been repaid")
    end

    it "rejects an expense already repaid by a transfer" do
      repayment_by_transfer(expense, create(:disbursement, event:)).save!(validate: false)

      expect(repayment_by(income)).not_to be_valid
    end

    it "frees what a failed transfer repaid" do
      repayment_by_transfer(expense, create(:disbursement, :rejected, event:)).save!(validate: false)

      expect(expense.ledger_item.unrepaid_cents).to eq(100_00)
      expect(repayment_by(income)).to be_valid
    end
  end

  describe "an expense whose amount changes after it's repaid" do
    before { repayment_by(income).save! }

    it "can have the difference repaid when it grows" do
      expense.update!(amount_cents: -120_00)

      expect(expense.ledger_item.reload.unrepaid_cents).to eq(20_00)
      expect(Repayment.unrepaid_ledger_items(event)).to include(expense.ledger_item)
      expect(repayment_by(create(:canonical_transaction, event:, amount_cents: 20_00))).to be_valid
    end

    it "has nothing left to repay when it shrinks" do
      expense.update!(amount_cents: -80_00)

      expect(expense.ledger_item.reload.unrepaid_cents).to eq(0)
      expect(Repayment.unrepaid_ledger_items(event)).not_to include(expense.ledger_item)
    end
  end

  describe ".match_candidates" do
    it "matches an expense with unused income of up to what's left to repay" do
      income
      smaller = create(:canonical_transaction, event:, amount_cents: 50_00)
      create(:canonical_transaction, event:, amount_cents: 100_01)
      used = create(:canonical_transaction, event:, amount_cents: 100_00)
      repayment_by(used, create(:canonical_transaction, event:, amount_cents: -100_00)).save!

      expect(Repayment.match_candidates(expense.ledger_item.reload, member)).to contain_exactly(income.ledger_item, smaller.ledger_item)

      repayment_by(create(:canonical_transaction, event:, amount_cents: 60_00)).save!

      expect(Repayment.match_candidates(expense.ledger_item.reload, member)).to be_empty
    end

    it "matches income with unrepaid expenses that have at least that much left to repay" do
      expense
      create(:canonical_transaction, event:, amount_cents: -50_00)
      partly_repaid = create(:canonical_transaction, event:, amount_cents: -150_00)
      repayment_by(create(:canonical_transaction, event:, amount_cents: 60_00), partly_repaid).save!

      expect(Repayment.match_candidates(income.ledger_item.reload, member)).to contain_exactly(expense.ledger_item)
    end

    it "includes pending expenses" do
      expense.ledger_item.update_columns(status: "pending")

      expect(described_class.match_candidates(income.ledger_item.reload, member)).to contain_exactly(expense.ledger_item)
      expect(described_class.match_candidates(expense.ledger_item.reload, member)).to contain_exactly(income.ledger_item)
    end

    it "matches nothing once the transaction is already part of a repayment" do
      repayment_by(income).save!
      create(:canonical_transaction, event:, amount_cents: -100_00)

      expect(Repayment.match_candidates(income.ledger_item.reload, member)).to be_empty
    end
  end

  describe ".repaying_ledger_items, for transfers from other organizations" do
    let(:event) { create(:event, is_public: false) }
    let(:sender) { create(:event) }
    let(:other_sender) { create(:event) }
    let!(:from_sender) { transfer_into(event, from: sender) }
    let!(:from_other_sender) { transfer_into(event, from: other_sender) }
    let!(:unrepaid_expense) { create(:canonical_transaction, event:, amount_cents: -40_00) }
    let(:user) { create(:user) }

    def transfer_into(event, from:)
      disbursement = create(:disbursement, :deposited, source_event: from, event:, amount: 100_00)
      create(:canonical_transaction, event:, amount_cents: 100_00).ledger_item.tap do |item|
        item.update_columns(linked_object_type: "Disbursement::Incoming", linked_object_id: disbursement.id)
      end
    end

    def role(event, role) = create(:organizer_position, user:, event:, role:)

    def offered = described_class.repaying_ledger_items(event, user)
    def may_mark?(item) = Ledger::ItemPolicy.new(item, user:).apply(:mark_repayment?)

    it "offers a member of both organizations only transfers from organizations they belong to" do
      role(event, :member)
      role(sender, :member)

      expect(offered).to contain_exactly(from_sender)
      expect(may_mark?(from_sender)).to be(true)
    end

    it "offers a parent organization manager transfers between parent and child" do
      event.update!(parent: sender)
      role(sender, :manager)

      expect(offered).to contain_exactly(from_sender)
      expect(may_mark?(from_sender)).to be(true)
    end

    it "offers an admin every transfer into the receiver" do
      admin = create(:user, :make_admin)

      expect(described_class.repaying_ledger_items(event, admin)).to contain_exactly(from_sender, from_other_sender)
      expect(Ledger::ItemPolicy.new(from_other_sender, user: admin).apply(:mark_repayment?)).to be(true)
    end

    it "offers nothing to a member of only the receiver" do
      role(event, :member)

      expect(offered).to be_empty
      expect(described_class.needs_both_orgs_to_mark?(from_sender, user)).to be(true)
    end

    it "offers nothing to a member of only the sender, even with read access on the receiver" do
      role(sender, :member)
      role(event, :reader)

      expect(offered).to be_empty
      expect(may_mark?(from_sender)).to be(false)
      expect(described_class.needs_both_orgs_to_mark?(from_sender, user)).to be(true)
    end

    it "leaves out transfers from organizations that have locked the user out for not enabling two-factor authentication" do
      other_sender.update!(parent: create(:event))
      role(event, :member)
      role(sender, :member)
      role(other_sender.parent, :manager)
      expect(described_class.repaying_ledger_items(event, User.find(user.id))).to contain_exactly(from_sender, from_other_sender)

      [sender, other_sender.parent].each { |requiring_event| require_two_factor_authentication!(requiring_event, at: 8.days.ago) }

      expect(offered).to be_empty
      expect(described_class.needs_both_orgs_to_mark?(from_sender, user)).to be(true)
    end

    context "when the receiver is transparent" do
      let(:event) { create(:event, is_public: true) }

      it "offers nothing to a member of only the sender, and flags missing receiver membership" do
        role(sender, :member)

        expect(offered).to be_empty
        expect(may_mark?(from_sender)).to be(false)
        expect(described_class.needs_both_orgs_to_mark?(from_sender, user)).to be(true)
      end

      it "offers nothing to a member of an unrelated organization" do
        role(create(:event), :member)

        expect(offered).to be_empty
        expect(described_class.needs_both_orgs_to_mark?(from_sender, user)).to be(false)
      end
    end

    it "offers nothing to a reader of both organizations" do
      role(event, :reader)
      role(sender, :reader)

      expect(offered).to be_empty
      expect(may_mark?(from_sender)).to be(false)
      expect(described_class.needs_both_orgs_to_mark?(from_sender, user)).to be(false)
    end

    it "leaves out a transfer being split, until the split is canceled" do
      role(event, :member)
      role(sender, :member)
      role(other_sender, :member)
      split = Repayment::Split.create!(original_disbursement: from_sender.linked_object.disbursement)

      expect(offered).to contain_exactly(from_other_sender)

      split.update!(canceled_at: Time.current)

      expect(offered).to contain_exactly(from_sender, from_other_sender)
    end

    it "leaves out the transfers a split sends" do
      role(event, :member)
      role(sender, :member)
      role(other_sender, :member)
      split = Repayment::Split.create!(original_disbursement: from_sender.linked_object.disbursement)
      from_other_sender.linked_object.disbursement.update_columns(repayment_split_id: split.id)

      expect(offered).to be_empty
    end

    it "doesn't flag missing membership for an admin or an already-split transfer" do
      role(sender, :member)
      Repayment::Split.create!(original_disbursement: from_sender.linked_object.disbursement)

      expect(described_class.needs_both_orgs_to_mark?(from_sender, user)).to be(false)

      admin = create(:user, :make_admin)
      expect(described_class.needs_both_orgs_to_mark?(from_other_sender, admin)).to be(false)
    end

    it "doesn't flag missing membership when there's no expense left to repay" do
      role(event, :member)
      expect(described_class.needs_both_orgs_to_mark?(from_sender, user)).to be(true)

      money_in = create(:canonical_transaction, event:, amount_cents: 40_00)
      described_class.create!(repaying_ledger_item: money_in.ledger_item.reload, repaid_ledger_item: unrepaid_expense.ledger_item.reload, amount_cents: 40_00, created_by: user)

      expect(described_class.needs_both_orgs_to_mark?(from_sender, user)).to be(false)
    end

    context "with a payment, or a transfer a fee was charged on" do
      let(:member_of_both) { create(:user).tap { |u| [event, sender].each { |e| create(:organizer_position, user: u, event: e, role: :member) } } }

      it "isn't splittable, so it's only offered an expense it fits in whole" do
        role(event, :member)

        { transfer_type: "payment" }.merge(should_charge_fee: true).each do |attribute, value|
          transfer = from_sender.linked_object.disbursement
          original = transfer[attribute]
          transfer.update_columns(attribute => value)
          item = Ledger::Item.find(from_sender.id)

          expect(described_class.splittable_transfer?(item)).to be(false)
          # The $40 expense can't take the whole $100.
          expect(described_class.markable?(item, member_of_both)).to be(false)
          expect(described_class.needs_both_orgs_to_mark?(item, user)).to be(false)

          transfer.update_columns(attribute => original)
        end

        expect(described_class.splittable_transfer?(Ledger::Item.find(from_sender.id))).to be(true)
        expect(described_class.markable?(Ledger::Item.find(from_sender.id), member_of_both)).to be(true)
      end

      it "is still offered, and flagged for missing membership, with an expense it fits in whole" do
        role(event, :member)
        create(:canonical_transaction, event:, amount_cents: -100_00)
        from_sender.linked_object.disbursement.update_columns(transfer_type: "payment")
        item = Ledger::Item.find(from_sender.id)

        expect(described_class.markable?(item, member_of_both)).to be(true)
        expect(described_class.needs_both_orgs_to_mark?(item, user)).to be(true)
      end
    end
  end

  describe ".not_failed" do
    it "includes repayments by a ledger item and excludes failed transfers" do
      by_income = repayment_by(income).tap(&:save!)
      rejected_expense = create(:canonical_transaction, event:, amount_cents: -100_00)
      rejected = repayment_by_transfer(rejected_expense, create(:disbursement, :rejected, event:))
      rejected.save!(validate: false)

      expect(Repayment.not_failed).to include(by_income)
      expect(Repayment.not_failed).not_to include(rejected)
    end
  end

  describe "database constraint" do
    it "requires exactly one of a disbursement or a repaying ledger item" do
      neither = Repayment.new(repaid_ledger_item: expense.ledger_item, amount_cents: 100_00)
      both = repayment_by(income).tap { |r| r.disbursement = create(:disbursement, event:) }

      expect(neither).not_to be_valid
      expect(both).not_to be_valid
      expect { neither.save!(validate: false) }.to raise_error(ActiveRecord::StatementInvalid, /repayments_disbursement_or_repaying_ledger_item/)
      expect { both.save!(validate: false) }.to raise_error(ActiveRecord::StatementInvalid, /repayments_disbursement_or_repaying_ledger_item/)
    end
  end
end
