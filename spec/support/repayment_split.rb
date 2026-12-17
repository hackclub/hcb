# frozen_string_literal: true

RSpec.shared_context "a splittable transfer" do
  let(:sender) { create(:event, :with_positive_balance) }
  let(:original) { create(:disbursement, :deposited, source_event: sender, event:, amount: 100_00, name: "Supplies") }
  let(:incoming_item) do
    transaction = create(:canonical_transaction, event:, amount_cents: original.amount, memo: original.incoming_disbursement.short_code_memo)
    transaction.ledger_item.update!(linked_object: original.incoming_disbursement)
    transaction.ledger_item.reload
  end
  let(:pizza) { create(:canonical_transaction, event:, amount_cents: -60_00, memo: "Pizza").ledger_item }
  let(:tape) { create(:canonical_transaction, event:, amount_cents: -40_00, memo: "Tape").ledger_item }
  let(:split_expenses) { [pizza, tape] }
  let(:split) do
    RepaymentService::Split.new(ledger_item: incoming_item, repaid_ledger_item_hashids: split_expenses.map(&:hashid), created_by: user).run
  end
end

RSpec.shared_examples "a repayment split transaction" do
  include_context "a splittable transfer"

  let(:event) { create(:event) }
  let(:user) { create(:organizer_position, event:, role: :manager).user }

  before do
    create(:organizer_position, event: sender, user:, role: :manager)
    create_session(user, verified: true)
  end

  it "offers the multi-expense picker even when only smaller expenses exist" do
    pizza
    tape

    show_transaction(incoming_item)

    page = Nokogiri::HTML5(response.body)
    expect(page.text).to include("Reverse HCB transfer", "This was a repayment")
    picker = page.at_css("dialog#mark_repayment_#{incoming_item.hashid}")
    expect(picker.text).to include("Otherwise, your selection must total $100.00 or less left to repay; HCB will request a reversing transfer, a repayment transfer for each expense, and an internal transfer for anything left over.")
    expect(picker.at_css("input[type=submit][disabled][data-disable]")).to be_present
  end

  it "hides reversal on the original and both kinds of split transfer" do
    reversal, repayment = split
    [incoming_item, reversal.incoming_disbursement.ledger_item, repayment.incoming_disbursement.ledger_item].each do |item|
      show_transaction(item)

      expect(response).to be_successful
      expect(response.body).not_to include("Reverse HCB transfer")
    end
  end

  context "with a remainder" do
    let(:split_expenses) { [pizza] }

    it "shows the review notice and hides reversal on the remainder" do
      show_transaction(split.last.incoming_disbursement.ledger_item)

      expect(response.body).to include("Remainder of", "after 1 repayment")
      expect(Nokogiri::HTML5(response.body).text).to include("Part of a repayment split awaiting HCB staff review. Neither organization's balance changes.")
      expect(response.body).not_to include("Reverse HCB transfer")
    end
  end

  it "does not imply a rejected repayment changed the balance" do
    split.first.reject_group!

    show_transaction(split.second.incoming_disbursement.ledger_item.reload)

    expect(response.body).to include("Rejected repayment split", "Supplies was not changed.")
    expect(response.body).not_to include("HCB transfers are immediately reflected")
  end

  it "explains the balance on a repayment awaiting review" do
    show_transaction(split.second.incoming_disbursement.ledger_item)

    expect(Nokogiri::HTML5(response.body).text).to include("Part of a repayment split awaiting HCB staff review. Neither organization's balance changes.")
    expect(response.body).not_to include("HCB transfers are immediately reflected")
  end
end
