# frozen_string_literal: true

require "rails_helper"

# What SuggestedPairingsController tells ReceiptService::MatchLog (see suggested_pairings_controller_spec.rb for the rest of it).
RSpec.describe SuggestedPairingsController, type: :controller do
  include SessionSupport

  let_it_be(:user) { create(:user) }
  # One card charge for the file; each example's pairing and receipt roll back.
  let_it_be(:ledger_item) { create_card_charge(user:) }
  let(:receipt) { create_bin_receipt(user:, suggested_memo: "🏷️ Event stickers") }
  let!(:run) { create_match_run(receipt:, llm: ledger_item) }
  let(:pairing) { SuggestedPairing.create!(receipt:, ledger_item:, distance: 10, aasm_state: "unreviewed") }

  before do
    create_session(user, verified: true)
  end

  describe "#accept" do
    it "records the acceptance as feedback on the model's answer" do
      expect { post :accept, params: { id: pairing.id }, format: :turbo_stream }.to change(match_events, :count).by(2)

      expect(response).to be_successful
      expect(match_events.first).to have_attributes(name: "Receipt suggestion accepted", user_id: user.id)
      expect(match_events.first.properties).to include("receipt_id" => receipt.id, "ledger_item_id" => ledger_item.id)
      expect(match_events.last).to have_attributes(name: "Receipt memo declined", user_id: user.id)
      expect(receipt.reload.receiptable).to eq(ledger_item)
    end

    it "also records the suggested memo being used when it's accepted with the pairing" do
      post :accept, params: { id: pairing.id, memo: "true" }, format: :turbo_stream

      expect(match_events.pluck(:name)).to contain_exactly("Receipt suggestion accepted", "Receipt memo accepted")
    end
  end

  describe "#ignore" do
    it "records the suggestion being ignored" do
      post :ignore, params: { id: pairing.id }, format: :turbo_stream

      expect(match_events.last).to have_attributes(name: "Receipt suggestion ignored")
      expect(match_events.last.properties).to include("ledger_item_id" => ledger_item.id)
      expect(pairing.reload).to be_ignored
    end
  end
end
