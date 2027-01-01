# frozen_string_literal: true

require "rails_helper"

RSpec.describe Maintenance::BackfillInvoicePaidAtTask do
  before do
    allow_any_instance_of(Sponsor).to receive(:create_stripe_customer).and_return(true)
    allow_any_instance_of(described_class).to receive(:sleep)
  end

  let(:paid_at) { Time.utc(2025, 3, 4, 5, 6, 7) }
  let(:invoice) { create(:invoice, aasm_state: "paid_v2", stripe_invoice_id: "in_test") }

  def stub_stripe_invoice(paid_at)
    allow(StripeService::Invoice).to receive(:retrieve)
      .and_return(Stripe::Invoice.construct_from(id: "in_test", status_transitions: { paid_at: paid_at&.to_i }))
  end

  it "only collects paid invoices without a payment time" do
    paid = %w[paid_v2 deposited_v2 refunded_v2].map { |aasm_state| create(:invoice, aasm_state:) }
    create(:invoice, aasm_state: "open_v2")
    create(:invoice, aasm_state: "void_v2")
    create(:invoice, aasm_state: "paid_v2", paid_v2_at: Time.current)

    expect(described_class.collection).to match_array(paid)
  end

  it "stores Stripe's payment time without touching the invoice, and is then done with it" do
    invoice.update_columns(updated_at: 1.year.ago)
    stub_stripe_invoice(paid_at)

    expect { described_class.process(invoice) }.not_to(change { [invoice.reload.updated_at, invoice.versions.count] })

    expect(StripeService::Invoice).to have_received(:retrieve).once
    expect(invoice.paid_v2_at).to eq(paid_at)
    expect(described_class.collection).to be_empty
  end

  it "logs and skips an invoice that no longer exists" do
    allow(StripeService::Invoice).to receive(:retrieve)
      .and_raise(Stripe::InvalidRequestError.new("No such invoice", "invoice", code: "resource_missing"))
    allow(Rails.logger).to receive(:warn)

    described_class.process(invoice)

    expect(Rails.logger).to have_received(:warn).with(/skipped invoice #{invoice.id}: not found/)
    expect(described_class.collection).to contain_exactly(invoice)
  end

  it "skips an invoice without a Stripe invoice or a payment time" do
    stub_stripe_invoice(nil)
    without_stripe_invoice = create(:invoice, aasm_state: "paid_v2", stripe_invoice_id: nil)

    described_class.process(invoice)
    described_class.process(without_stripe_invoice)

    expect(StripeService::Invoice).to have_received(:retrieve).once
    expect(described_class.collection).to contain_exactly(invoice, without_stripe_invoice)
  end

  it "retries when rate limited" do
    remote_invoice = Stripe::Invoice.construct_from(id: "in_test", status_transitions: { paid_at: paid_at.to_i })
    responses = [-> { raise Stripe::RateLimitError }, -> { remote_invoice }]
    allow(StripeService::Invoice).to receive(:retrieve) { responses.shift.call }

    described_class.process(invoice)

    expect(invoice.reload.paid_v2_at).to eq(paid_at)
  end

  it "stops the run on a lasting rate limit or any other Stripe error" do
    allow(StripeService::Invoice).to receive(:retrieve).and_raise(Stripe::RateLimitError)
    expect { described_class.process(invoice) }.to raise_error(Stripe::RateLimitError)
    expect(StripeService::Invoice).to have_received(:retrieve).exactly(described_class::MAX_RETRIES + 1).times

    allow(StripeService::Invoice).to receive(:retrieve).and_raise(Stripe::InvalidRequestError.new("Bad request", nil))
    expect { described_class.process(invoice) }.to raise_error(Stripe::InvalidRequestError)
  end
end
