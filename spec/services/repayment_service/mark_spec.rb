# frozen_string_literal: true

require "rails_helper"

RSpec.describe RepaymentService::Mark do
  let_it_be(:event) { create(:event) }
  let_it_be(:user) { create(:user) }
  let_it_be(:expense) { create(:canonical_transaction, event:, amount_cents: -100_00, memo: "Pizza", category_slug: "food-fun") }
  let(:income) { create(:canonical_transaction, event:, amount_cents: 100_00, memo: "Venmo from Sam") }

  # The examples about transfers set up their own roles.
  before { |example| create(:organizer_position, user:, event:, role: :member) unless example.metadata[:own_roles] }

  def mark(from, to)
    described_class.new(ledger_item: from.ledger_item.reload, other_ledger_item_hashid: to.ledger_item.reload.hashid, created_by: user).run
  end

  it "marks income as repaying an expense" do
    repayment = mark(income, expense)

    expect(repayment).to be_persisted
    expect(repayment.repaid_ledger_item).to eq(expense.ledger_item)
    expect(repayment.repaying_ledger_item).to eq(income.ledger_item)
    expect(repayment.amount_cents).to eq(100_00)
    expect(repayment.created_by).to eq(user)
  end

  it "marks an expense as repaid by income" do
    repayment = mark(expense, income)

    expect(repayment.repaid_ledger_item).to eq(expense.ledger_item)
    expect(repayment.repaying_ledger_item).to eq(income.ledger_item)
  end

  it "gives the income the expense's category, leaving the expense's alone" do
    mark(income, expense)

    expect(expense.reload.category.slug).to eq("food-fun")
    expect(income.reload.category.slug).to eq("food-fun")
  end

  it "marks smaller income as repaying part of an expense, and more income as repaying the rest" do
    partial = create(:canonical_transaction, event:, amount_cents: 60_00)

    expect(mark(partial, expense).amount_cents).to eq(60_00)
    expect(expense.reload.category.slug).to eq("food-fun")
    expect(Repayment.match_candidates(expense.ledger_item.reload, user)).to be_empty # the $100 income no longer fits

    rest = create(:canonical_transaction, event:, amount_cents: 40_00)
    mark(expense, rest)

    expect(expense.ledger_item.unrepaid_cents).to eq(0)
    expect([expense, partial, rest].map { |ct| ct.reload.category.slug }).to all(eq("food-fun"))
  end

  it "won't match two expenses" do
    other_expense = create(:canonical_transaction, event:, amount_cents: -100_00)

    expect { mark(expense, other_expense) }.to raise_error(described_class::UserError, "That transaction can't be matched with this one.")
  end

  it "won't match a transaction on another organization's ledger" do
    elsewhere = create(:canonical_transaction, event: create(:event), amount_cents: 100_00)

    expect { mark(expense, elsewhere) }.to raise_error(described_class::UserError, "That transaction can't be matched with this one.")
  end

  it "won't reuse income that already repaid something" do
    mark(income, expense)
    other_expense = create(:canonical_transaction, event:, amount_cents: -100_00)

    expect { mark(income, other_expense) }.to raise_error(described_class::UserError)
  end

  describe "with a settled transfer from another organization", :own_roles do
    let_it_be(:sender) { create(:event) }
    let_it_be(:transfer) { create(:disbursement, :deposited, source_event: sender, event:, amount: 100_00) }
    let(:income) { on_transfer_side(create(:canonical_transaction, event:, amount_cents: 100_00), transfer.incoming_disbursement) }
    let(:outgoing) { on_transfer_side(create(:canonical_transaction, event: sender, amount_cents: -100_00, category_slug: "internal-transfer"), transfer.outgoing_disbursement) }

    def on_transfer_side(transaction, side)
      transaction.ledger_item.update_columns(linked_object_type: side.class.polymorphic_name, linked_object_id: side.id)
      transaction
    end

    before { outgoing }

    it "gives both sides of the transfer the expense's category" do
      create(:organizer_position, user:, event: sender, role: :manager)
      create(:organizer_position, user:, event:, role: :member)

      mark(income, expense)

      expect(income.reload.category.slug).to eq("food-fun")
      expect(outgoing.reload.category.slug).to eq("food-fun")
    end

    it "marks a pending expense as repaid by a settled transfer" do
      create(:organizer_position, user:, event: sender, role: :member)
      create(:organizer_position, user:, event:, role: :member)
      expense.ledger_item.update_columns(status: "pending")

      repayment = mark(income, expense)

      expect(repayment).to be_persisted
      expect(repayment.repaid_ledger_item).to eq(expense.ledger_item)
    end

    it "can be linked from the sender's side by a member of both organizations" do
      create(:organizer_position, user:, event: sender, role: :member)
      create(:organizer_position, user:, event:, role: :member)
      income

      from_sender = Repayment.markable_item(outgoing.ledger_item.reload)
      repayment = described_class.new(ledger_item: from_sender, other_ledger_item_hashid: expense.ledger_item.reload.hashid, created_by: user).run

      expect(repayment.repaying_ledger_item).to eq(income.ledger_item)
      expect(outgoing.reload.category.slug).to eq("food-fun")
    end

    it "can be linked by an admin without membership in either organization" do
      admin = create(:user, :make_admin)

      described_class.new(ledger_item: income.ledger_item.reload, other_ledger_item_hashid: expense.ledger_item.reload.hashid, created_by: admin).run

      expect(outgoing.reload.category.slug).to eq("food-fun")
    end

    it "isn't offered to a member of only the recipient" do
      create(:organizer_position, user:, event:, role: :member)

      expect(Repayment.match_candidates(expense.ledger_item.reload, user)).to be_empty
      expect { mark(income, expense) }.to raise_error(described_class::UserError, "That transaction can't be matched with this one.")
      expect(outgoing.reload.category.slug).to eq("internal-transfer")
    end

    it "isn't offered to a member of only the sender, even with read access on the recipient" do
      create(:organizer_position, user:, event: sender, role: :member)
      create(:organizer_position, user:, event:, role: :reader)

      expect(Ledger::ItemPolicy.new(income.ledger_item, user: user).apply(:mark_repayment?)).to be(false)
      expect(Repayment.match_candidates(expense.ledger_item.reload, user)).to be_empty
      expect { mark(income, expense) }.to raise_error(described_class::UserError, "That transaction can't be matched with this one.")
    end

    it "isn't offered to someone who's only a reader of each organization" do
      create(:organizer_position, user:, event:, role: :reader)
      create(:organizer_position, user:, event: sender, role: :reader)

      expect(Repayment.match_candidates(expense.ledger_item.reload, user)).to be_empty
      expect(Repayment.match_candidates(income.ledger_item.reload, user)).to be_empty
      expect { mark(income, expense) }.to raise_error(described_class::UserError, "That transaction can't be matched with this one.")
      expect(income.reload.category).to be_nil
      expect(outgoing.reload.category.slug).to eq("internal-transfer")
    end

    it "clears the sender's category when the expense has none" do
      create(:organizer_position, user:, event: sender, role: :member)
      create(:organizer_position, user:, event:, role: :member)
      expense.category_mapping.destroy!

      mark(income, expense)

      expect(outgoing.reload.category).to be_nil
    end

    it "won't mark a transfer that hasn't been deposited, since it can still be rejected" do
      create(:organizer_position, user:, event: sender, role: :member)
      create(:organizer_position, user:, event:, role: :member)
      transfer.update_columns(aasm_state: "in_transit")

      expect(Repayment.match_candidates(expense.ledger_item.reload, user)).to be_empty
    end

    # A payment sent in place of a repayment should be fixable like a plain transfer (#15894).
    it "marks a deposited payment like a transfer, giving both sides the expense's category" do
      create(:organizer_position, user:, event: sender, role: :manager)
      create(:organizer_position, user:, event:, role: :member)
      transfer.update_columns(transfer_type: "payment")

      expect(Repayment.match_candidates(expense.ledger_item.reload, user)).to include(income.ledger_item)

      mark(income, expense)

      expect(income.reload.category.slug).to eq("food-fun")
      expect(outgoing.reload.category.slug).to eq("food-fun")
    end

    it "won't mark a transfer that was sent as a repayment" do
      create(:organizer_position, user:, event: sender, role: :member)
      create(:organizer_position, user:, event:, role: :member)
      transfer.update_columns(transfer_type: "repayment")

      expect { mark(income, expense) }.to raise_error(described_class::UserError, "That transaction can't be matched with this one.")
    end

    it "allows marking a transfer back from the original organization as repaying an outgoing repayment" do
      create(:organizer_position, user:, event: sender, role: :manager)
      create(:organizer_position, user:, event:, role: :manager)

      mark(income, expense)

      reversal = create(:disbursement, :deposited, source_event: event, event: sender, amount: 100_00)
      reversal_in = on_transfer_side(create(:canonical_transaction, event: sender, amount_cents: 100_00, category_slug: "internal-transfer"), reversal.incoming_disbursement)
      reversal_out = on_transfer_side(create(:canonical_transaction, event:, amount_cents: -100_00, category_slug: "internal-transfer"), reversal.outgoing_disbursement)

      expect(Repayment.markable_item(outgoing.ledger_item.reload)).to eq(outgoing.ledger_item)

      repayment = mark(reversal_in, outgoing)

      expect(repayment.repaid_ledger_item).to eq(outgoing.ledger_item)
      expect(reversal_in.reload.category.slug).to eq("food-fun")
      expect(reversal_out.reload.category.slug).to eq("food-fun")
    end
  end

  it "won't match more than what's left to repay, and leaves categories alone" do
    larger = create(:canonical_transaction, event:, amount_cents: 150_00)

    expect { mark(larger, expense) }.to raise_error(described_class::UserError, "That transaction can't be matched with this one.")
    expect(Repayment.count).to eq(0)
    expect(expense.reload.category.slug).to eq("food-fun")
  end
end
