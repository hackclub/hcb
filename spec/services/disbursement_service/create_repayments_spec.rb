# frozen_string_literal: true

require "rails_helper"

RSpec.describe DisbursementService::CreateRepayments do
  let(:requestor) { create(:user) }
  let(:source_event) { create(:event, :with_positive_balance) } # $1,000
  let(:destination_event) { create(:event) }
  let(:pizza) { create(:canonical_transaction, event: destination_event, amount_cents: -100_00, memo: "Pizza").ledger_item.reload }
  let(:soda) { create(:canonical_transaction, event: destination_event, amount_cents: -20_00, memo: "Soda").ledger_item.reload }

  before { create(:organizer_position, event: source_event, user: requestor) }

  def repay(items, amount:, name: "Repaying", **options)
    described_class.new(
      repaid_ledger_items: items,
      name:,
      amount:,
      requested_by_id: requestor.id,
      source_event_id: source_event.id,
      destination_event_id: destination_event.id,
      **options
    ).run
  end

  it "repays one transaction with one transfer, which can be for part of it" do
    disbursements = repay([pizza], amount: "40.00", name: "Half the pizza")

    expect(disbursements.sole).to have_attributes(name: "Half the pizza", amount: 40_00, transfer_type: "repayment", repaid_ledger_item: pizza)
  end

  it "repays several transactions with a transfer each, for what's left of it" do
    disbursements = repay([soda, pizza], amount: "120.00")

    expect(disbursements.map { |d| [d.name, d.amount, d.repaid_ledger_item] }).to contain_exactly(["Repaying #{pizza.memo}", 100_00, pizza], ["Repaying #{soda.memo}", 20_00, soda])
  end

  it "requires the amount to be the total of several" do
    expect { repay([pizza, soda], amount: "100.00") }.to raise_error(DisbursementService::Create::UserError, /must match the selected transaction total/)
    expect(Disbursement.count).to eq(0)
  end

  it "checks the balance covers all of them together" do
    big = create(:canonical_transaction, event: destination_event, amount_cents: -990_00).ledger_item.reload

    expect { repay([big, soda], amount: "1010.00") }.to raise_error(DisbursementService::Create::UserError, /enough money/)
    expect(Disbursement.count).to eq(0)
  end

  it "makes none when one fails" do
    allow(DisbursementService::Create).to receive(:new).and_call_original
    allow(DisbursementService::Create).to receive(:new).with(hash_including(repaid_ledger_item_id: soda.id)).and_raise(DisbursementService::Create::UserError, "nope")

    expect { repay([pizza, soda], amount: "120.00") }.to raise_error(DisbursementService::Create::UserError, "nope")
    expect(Disbursement.count).to eq(0)
  end

  it "requires a transaction" do
    expect { repay([], amount: "1.00") }.to raise_error(DisbursementService::Create::UserError, "Choose the transaction you're repaying.")
  end
end
