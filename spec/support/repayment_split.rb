# frozen_string_literal: true

RSpec.shared_context "a splittable transfer" do
  let(:sender) { create(:event, :with_positive_balance) }
  let(:original) { create(:disbursement, :deposited, source_event: sender, event:, amount: 100_00, name: "Supplies") }
  let(:incoming_item) do
    transaction = create(:canonical_transaction, event:, amount_cents: original.amount)
    transaction.ledger_item.update!(linked_object: original.incoming_disbursement)
    transaction.ledger_item.reload
  end
  let(:pizza) { create(:canonical_transaction, event:, amount_cents: -60_00, memo: "Pizza").ledger_item }
  let(:tape) { create(:canonical_transaction, event:, amount_cents: -40_00, memo: "Tape").ledger_item }
  let(:split) do
    RepaymentService::Split.new(ledger_item: incoming_item, repaid_ledger_item_hashids: [pizza.hashid, tape.hashid], created_by: user).run
  end
end
