# frozen_string_literal: true

require "rails_helper"

# What HcbCodesController#update tells ReceiptService::MatchLog about a suggested memo (see hcb_codes_controller_spec.rb
# for the rest of it).
RSpec.describe HcbCodesController, type: :controller do
  include SessionSupport

  let_it_be(:event) { create(:event) }
  let_it_be(:hcb_code) { create(:canonical_pending_transaction, event:).local_hcb_code }
  let_it_be(:user) { create(:user) }

  before_all do
    create(:organizer_position, event:, user:, role: :member)
  end

  before do
    create_session(user, verified: true)
    create_bin_receipt(user:, suggested_memo: "☕ Coffee from Cafe").update!(receiptable: hcb_code.ledger_item)
  end

  it "records the suggested memo being kept as it was" do
    patch :update, params: { id: hcb_code.hashid, hcb_code: { memo: "☕ Coffee from Cafe", saw_suggestion: "true" } }

    expect(match_events.sole).to have_attributes(name: "Receipt memo accepted", user_id: user.id)
  end

  it "records the suggested memo being edited, with what the person wrote" do
    Flipper.enable_actor(:receipt_matching_shadow, user)
    patch :update, params: { id: hcb_code.hashid, hcb_code: { memo: "Coffee for the team", saw_suggestion: "true" } }

    expect(match_events.sole).to have_attributes(name: "Receipt memo edited")
    expect(match_events.sole.properties).not_to have_key("memo")
    expect(Receipt::SendMatchFeedbackJob).to have_been_enqueued.with(hash_including("revised_output" => "Coffee for the team"))
  end

  it "records nothing for a rename that didn't use the suggestion" do
    patch :update, params: { id: hcb_code.hashid, hcb_code: { memo: "Coffee for the team" } }

    expect(match_events.count).to eq(0)
  end

  it "saves the rename without feedback when another receipt is attached, even without a suggested memo" do
    Flipper.enable_actor(:receipt_matching_shadow, user)
    create_bin_receipt(user:).update!(receiptable: hcb_code.ledger_item)

    expect do
      patch :update, params: { id: hcb_code.hashid, hcb_code: { memo: "Coffee for the team", saw_suggestion: "true" } }
    end.not_to have_enqueued_job(Receipt::SendMatchFeedbackJob)

    expect(hcb_code.ledger_item.reload.memo).to eq("Coffee for the team")
    expect(match_events.count).to eq(0)
  end

  it "records nothing when the memo it already showed is saved back" do
    patch :update, params: { id: hcb_code.hashid, hcb_code: { memo: hcb_code.memo, saw_suggestion: "true" } }

    expect(match_events.count).to eq(0)
  end
end
