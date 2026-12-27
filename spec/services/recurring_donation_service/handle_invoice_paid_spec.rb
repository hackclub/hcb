# frozen_string_literal: true

require "rails_helper"

RSpec.describe RecurringDonationService::HandleInvoicePaid do
  around { |example| PublicActivity.with_tracking { example.run } }

  let(:recurring_donation) do
    RecurringDonation.create!(
      event: create(:event),
      name: "Jane Smith",
      email: "jane@example.com",
      amount: 25_00,
      stripe_subscription_id: "sub_test",
      stripe_customer_id: "cus_test",
      stripe_status: "active"
    )
  end

  before do
    allow(StripeService::Charge).to receive(:update)
    allow(StripeService::PaymentIntent).to receive(:retrieve) do |id:, **|
      Stripe::PaymentIntent.construct_from(id:, amount: 25_00, amount_received: 25_00, status: "processing", client_secret: "#{id}_secret")
    end
    allow(PendingTransactionEngine::RawPendingDonationTransactionService::Donation::ImportSingle).to receive(:new).and_return(double(run: nil))
    allow(PendingTransactionEngine::CanonicalPendingTransactionService::ImportSingle::Donation).to receive(:new).and_return(double(run: nil))
    allow(PendingEventMappingEngine::Map::Single::Donation).to receive(:new).and_return(double(run: nil))
  end

  def pay_invoice(number)
    invoice = Stripe::Invoice.construct_from(
      id: "in_#{number}",
      subscription: recurring_donation.stripe_subscription_id,
      charge: "ch_#{number}",
      payment_intent: "pi_#{number}",
      amount_due: 25_00,
      amount_paid: 25_00
    )

    described_class.new(invoice).run
  end

  def payments = PublicActivity::Activity.where(key: "donation.paid").order(:id)

  it "logs each payment, marking only the first as the start of the donation" do
    3.times { |number| pay_invoice(number) }

    expect(payments.map(&:trackable)).to eq(recurring_donation.donations.order(:id).to_a)
    expect(payments.map { |activity| activity.parameters[:first_recurring_payment] }).to eq([true, nil, nil])
    expect(payments.map(&:owner)).to all(be_nil)
    expect(payments.map(&:event_id)).to all(eq(recurring_donation.event_id))
  end
end
