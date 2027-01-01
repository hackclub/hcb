# frozen_string_literal: true

require "rails_helper"

RSpec.describe Maintenance::BackfillPaymentCanceledAtTask, versioning: true do
  # A payment canceled before the column existed.
  def canceled_payment(canceled_at:)
    payment = travel_to(canceled_at - 1.day) { create(:payment) }
    travel_to(canceled_at) { payment.mark_canceled! }
    payment.update_columns(canceled_at: nil)
    payment
  end

  it "only collects canceled payments with no canceled_at" do
    missing = canceled_payment(canceled_at: 1.week.ago)
    create(:payment).mark_canceled!
    create(:payment)
    create(:payment, :rejected)

    expect(described_class.collection).to contain_exactly(missing)
  end

  it "uses the time of the version that canceled the payment" do
    canceled_at = 1.week.ago.change(usec: 0)
    payment = canceled_payment(canceled_at:)
    payment.update!(purpose: "Edited after it was canceled")
    updated_at = payment.reload.updated_at

    described_class.process(payment)

    expect(payment.reload.canceled_at).to eq(canceled_at)
    expect(payment.updated_at).to eq(updated_at)
  end

  it "falls back to updated_at when no version recorded the cancellation" do
    payment = canceled_payment(canceled_at: 1.week.ago)
    payment.versions.destroy_all

    described_class.process(payment)

    expect(payment.reload.canceled_at).to eq(payment.updated_at)
  end
end
