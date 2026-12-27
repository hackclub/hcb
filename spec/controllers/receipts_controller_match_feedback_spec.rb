# frozen_string_literal: true

require "rails_helper"

# What ReceiptsController tells ReceiptService::MatchLog (see receipts_controller_spec.rb for the rest of it).
RSpec.describe ReceiptsController, type: :controller do
  include SessionSupport

  let_it_be(:user) { create(:user) }
  let_it_be(:ledger_item) { create(:ledger_item) }
  let(:receipt) { create_bin_receipt(user:) }
  let!(:run) { create_match_run(receipt:, llm: ledger_item) }

  before do
    create_session(user, verified: true)
  end

  it "records a receipt the user attached to a transaction themselves" do
    users_charge = create_card_charge(user:) # linking is authorized against the user's own card, unlike the rest

    post :link, params: { receipt_id: receipt.id, receiptable_type: "Ledger::Item", receiptable_id: users_charge.id }, format: :turbo_stream

    expect(response).to be_successful
    expect(match_events.last).to have_attributes(name: "Receipt manually linked")
    expect(match_events.last.properties).to include("receipt_id" => receipt.id, "ledger_item_id" => users_charge.id)
  end

  it "records a match the user undid" do
    receipt.update!(receiptable: ledger_item)

    expect { post :reverse, params: { id: receipt.id }, format: :turbo_stream }
      .to have_enqueued_job(Receipt::SuggestPairingsJob).with(receipt, resuggestion: true)

    expect(receipt.reload.receiptable).to be_nil
    expect(match_events.last).to have_attributes(name: "Receipt match reversed")
    expect(match_events.last.properties).to include("ledger_item_id" => ledger_item.id)
    expect(Receipt::SendMatchFeedbackJob).not_to have_been_enqueued
  end

  it "records a receipt deleted from the bin, and still sends the feedback, though the receipt is gone" do
    expect { delete :destroy, params: { id: receipt.id }, format: :turbo_stream }
      .to have_enqueued_job(Receipt::SendMatchFeedbackJob)

    expect(Receipt.exists?(receipt.id)).to be(false)
  end

  it "doesn't record deleting a receipt that was on a transaction" do
    receipt.update!(receiptable: ledger_item)

    expect { delete :destroy, params: { id: receipt.id }, format: :turbo_stream }.not_to change(match_events, :count)
  end
end
