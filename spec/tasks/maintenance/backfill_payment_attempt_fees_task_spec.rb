# frozen_string_literal: true

require "rails_helper"

RSpec.describe Maintenance::BackfillPaymentAttemptFeesTask do
  def attempt_with_payout(*traits, **attrs)
    create(:payment_attempt, *traits, **attrs).tap do |attempt|
      attempt.update_columns(payout_type: "AchTransfer", payout_id: attempt.id)
    end
  end

  it "only collects sent attempts with a payout and no recorded fee" do
    sent = attempt_with_payout(:sent)
    successful = attempt_with_payout(:successful, payment: create(:payment))
    attempt_with_payout(:sent, payment: create(:payment), fee_cents: 0)
    attempt_with_payout(:under_review, payment: create(:payment))
    create(:payment_attempt, :sent, payment: create(:payment))

    expect(described_class.collection).to contain_exactly(sent, successful)
  end

  it "records the fee, even on a successful attempt" do
    attempt = attempt_with_payout(:successful)
    allow(attempt).to receive(:calculate_fee_cents).and_return(5_00)

    described_class.process(attempt)

    expect(attempt.reload.fee_cents).to eq(5_00)
  end

  it "leaves the fee unrecorded when it can't be worked out" do
    attempt = attempt_with_payout(:sent)
    allow(attempt).to receive(:calculate_fee_cents).and_return(nil)

    described_class.process(attempt)

    expect(attempt.reload.fee_cents).to be_nil
  end

  it "skips Wise transfers that only have a quoted USD amount" do
    attempt = attempt_with_payout(:sent)
    payout = WiseTransfer.new(quoted_usd_amount_cents: 110_00)
    allow(attempt).to receive_messages(payout:, calculate_fee_cents: 5_00)

    described_class.process(attempt)
    expect(attempt.reload.fee_cents).to be_nil

    payout.usd_amount_cents = 112_00
    described_class.process(attempt)
    expect(attempt.reload.fee_cents).to eq(5_00)
  end
end
