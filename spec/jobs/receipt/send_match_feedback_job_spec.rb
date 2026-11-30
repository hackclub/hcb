# frozen_string_literal: true

require "rails_helper"

RSpec.describe Receipt::SendMatchFeedbackJob do
  let(:attributes) { { "client_unique_id" => "receipt-match:abc.1", "sentiment" => "like", "creator_type" => "human" } }
  let(:feedback_service) { instance_double(Coolhand::FeedbackService, create_feedback: { id: 1 }) }

  before do
    allow(Coolhand.configuration).to receive_messages(enabled: true, api_key: "key")
    allow(Coolhand).to receive(:feedback_service).and_return(feedback_service)
  end

  it "sends the feedback to Coolhand" do
    described_class.perform_now(attributes)

    expect(feedback_service).to have_received(:create_feedback).with(client_unique_id: "receipt-match:abc.1", sentiment: "like", creator_type: "human")
  end

  it "doesn't retry, or fail, when Coolhand doesn't accept it" do
    allow(feedback_service).to receive(:create_feedback).and_return(nil)

    expect { described_class.perform_now(attributes) }.not_to have_enqueued_job(described_class)
  end

  it "sends nothing when Coolhand isn't set up" do
    allow(Coolhand.configuration).to receive(:enabled).and_return(false)
    expect(feedback_service).not_to receive(:create_feedback)

    described_class.perform_now(attributes)
  end
end
