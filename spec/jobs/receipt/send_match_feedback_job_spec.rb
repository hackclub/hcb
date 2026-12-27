# frozen_string_literal: true

require "rails_helper"

RSpec.describe Receipt::SendMatchFeedbackJob do
  let_it_be(:owner) { create(:user) }
  let(:attributes) { { "client_unique_id" => "receipt-match:abc.1", "sentiment" => "like", "creator_type" => "human", "receipt_owner_id" => owner.id } }
  let(:feedback_service) { instance_double(Coolhand::FeedbackService, create_feedback: { id: 1 }) }

  before do
    Flipper.enable_actor(:receipt_matching_shadow, owner)
    allow(Coolhand.configuration).to receive_messages(enabled: true, api_key: "key")
    allow(Coolhand).to receive(:feedback_service).and_return(feedback_service)
  end

  it "drops already queued feedback after the owner is removed from the cohort" do
    Flipper.disable_actor(:receipt_matching_shadow, owner)

    described_class.perform_now(attributes.merge("client_unique_id" => "receipt-extract:123", "revised_output" => "a human memo"))

    expect(feedback_service).not_to have_received(:create_feedback)
  end

  it "sends the feedback to Coolhand" do
    described_class.perform_now(attributes)

    expect(feedback_service).to have_received(:create_feedback)
      .with({ client_unique_id: "receipt-match:abc.1", sentiment: "like", creator_type: "human" }, raise_on_error: true)
  end

  it "drops queued match feedback after a reversal without dropping memo feedback" do
    receipt = create_bin_receipt(user: owner)
    run = create_match_run(receipt:, llm: create(:ledger_item))
    ReceiptService::MatchLog.record!(receipt:, kind: "reversed")

    described_class.perform_now(attributes.merge("client_unique_id" => run["request_id"]))
    expect(feedback_service).not_to have_received(:create_feedback)

    described_class.perform_now(attributes.merge("client_unique_id" => "receipt-extract:#{receipt.id}"))
    expect(feedback_service).to have_received(:create_feedback).once
  end

  it "reports a send Coolhand doesn't accept, without retrying or failing" do
    error = Coolhand::Error.new("the log failed to send")
    allow(feedback_service).to receive(:create_feedback).and_raise(error)
    allow(Rails.error).to receive(:report)

    expect { described_class.perform_now(attributes) }.not_to have_enqueued_job(described_class)

    expect(Rails.error).to have_received(:report).with(error, handled: true, context: { client_unique_id: "receipt-match:abc.1" })
  end

  it "sends nothing when Coolhand isn't set up" do
    allow(Coolhand.configuration).to receive(:enabled).and_return(false)
    expect(feedback_service).not_to receive(:create_feedback)

    described_class.perform_now(attributes)
  end

  it "does not report feedback on a memo whose extraction wasn't captured" do
    allow(feedback_service).to receive(:create_feedback).and_raise(Coolhand::HttpError.new("not found", status: 404))
    expect(Rails.error).not_to receive(:report)

    described_class.perform_now(attributes.merge("client_unique_id" => "receipt-extract:123"))
  end
end
