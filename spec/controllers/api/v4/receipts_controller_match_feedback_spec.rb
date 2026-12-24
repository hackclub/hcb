# frozen_string_literal: true

require "rails_helper"

# What Api::V4::ReceiptsController#destroy tells ReceiptService::MatchLog (see receipts_controller_spec.rb for the rest of it).
RSpec.describe Api::V4::ReceiptsController do
  let_it_be(:user) { create(:user) }
  let(:receipt) { create_bin_receipt(user:) }

  before do
    request.headers["Authorization"] = "Bearer #{create(:api_token, user:).plaintext_token}"
    create_match_run(receipt:, llm: create(:ledger_item))
  end

  it "records a receipt deleted from the bin once it's gone, keeps its run, and sends the feedback" do
    expect { delete(:destroy, params: { id: receipt.public_id, format: :json }) }.to have_enqueued_job(Receipt::SendMatchFeedbackJob)

    expect(response).to have_http_status(:ok), response.body
    expect(Receipt.exists?(receipt.id)).to be(false)
    expect(match_events.sole).to have_attributes(name: "Receipt deleted from bin", user_id: user.id)
    expect(match_runs.count).to eq(1)
  end

  it "records nothing for a receipt that was on a transaction" do
    receipt.update!(receiptable: create(:ledger_item))

    expect { delete(:destroy, params: { id: receipt.public_id, format: :json }) }.not_to change(match_events, :count)
  end
end
