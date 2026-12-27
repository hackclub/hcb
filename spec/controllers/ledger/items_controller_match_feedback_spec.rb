# frozen_string_literal: true

require "rails_helper"

# What Ledger::ItemsController#rename tells ReceiptService::MatchLog about a suggested memo (see items_controller_spec.rb
# for the rest of it).
RSpec.describe Ledger::ItemsController, type: :controller do
  include SessionSupport

  let_it_be(:event) { create(:event) }
  let_it_be(:item) { create(:ledger_item) }
  let_it_be(:user) { create(:user) }

  before_all do
    create(:ledger_mapping, :on_primary, ledger: event.ledger, ledger_item: item)
    create(:organizer_position, event:, user:, role: :member)
  end

  before do
    create_session(user, verified: true)
    create_bin_receipt(user:, suggested_memo: "☕ Coffee from Cafe").update!(receiptable: item)
  end

  it "records the suggested memo being kept as it was" do
    patch :rename, params: { item_id: item.hashid, ledger_item: { memo: "☕ Coffee from Cafe", saw_suggestion: "true" } }

    expect(match_events.sole).to have_attributes(name: "Receipt memo accepted", user_id: user.id)
  end

  it "records the suggested memo being edited, with what the person wrote" do
    Flipper.enable_actor(:receipt_matching_shadow, user)
    patch :rename, params: { item_id: item.hashid, ledger_item: { memo: "Coffee for the team", saw_suggestion: "true" } }

    expect(match_events.sole).to have_attributes(name: "Receipt memo edited")
    expect(match_events.sole.properties).not_to have_key("memo")
    expect(Receipt::SendMatchFeedbackJob).to have_been_enqueued.with(hash_including("revised_output" => "Coffee for the team"))
  end

  it "records nothing for a rename that didn't use the suggestion" do
    patch :rename, params: { item_id: item.hashid, ledger_item: { memo: "Coffee for the team" } }

    expect(match_events.count).to eq(0)
  end

  it "records nothing when the memo it already showed is saved back" do
    patch :rename, params: { item_id: item.hashid, ledger_item: { memo: item.memo, saw_suggestion: "true" } }

    expect(match_events.count).to eq(0)
  end

  it "records nothing when the transaction already had a memo of its own" do
    item.update_custom_memo!("Mine")

    patch :rename, params: { item_id: item.hashid, ledger_item: { memo: "Coffee for the team" } }

    expect(match_events.count).to eq(0)
  end
end
