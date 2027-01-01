# frozen_string_literal: true

require "rails_helper"

RSpec.describe RecurringDonation do
  def create_recurring_donation(stripe_status:)
    RecurringDonation.create!(
      event: create(:event),
      name: "Jane Smith",
      email: "jane@example.com",
      amount: 25_00,
      stripe_subscription_id: "sub_#{SecureRandom.alphanumeric(10)}",
      stripe_customer_id: "cus_test",
      stripe_status:
    )
  end

  def cancellations
    PublicActivity::Activity.where(key: "recurring_donation.canceled")
  end

  describe "logging cancellations" do
    around { |example| PublicActivity.with_tracking { example.run } }

    %w[active past_due unpaid trialing].each do |status|
      it "logs one ownerless cancellation for the organization when a #{status} donation is canceled" do
        recurring_donation = create_recurring_donation(stripe_status: status)

        recurring_donation.update!(stripe_status: "canceled")

        expect(cancellations.count).to eq(1)
        expect(cancellations.first).to have_attributes(trackable: recurring_donation, owner: nil, recipient: nil, event_id: recurring_donation.event_id)
      end
    end

    it "doesn't log again when a canceled donation is saved again" do
      recurring_donation = create_recurring_donation(stripe_status: "active")
      recurring_donation.update!(stripe_status: "canceled")

      recurring_donation.update!(canceled_at: Time.current)
      recurring_donation.update!(stripe_status: "canceled")

      expect(cancellations.count).to eq(1)
    end

    it "doesn't log a donation whose first payment never went through" do
      create_recurring_donation(stripe_status: "incomplete").update!(stripe_status: "canceled")
      create_recurring_donation(stripe_status: "incomplete").update!(stripe_status: "incomplete_expired")

      expect(cancellations).to be_empty
    end

    it "doesn't log other status changes" do
      recurring_donation = create_recurring_donation(stripe_status: "active")

      recurring_donation.update!(stripe_status: "past_due")
      recurring_donation.update!(stripe_status: "active")

      expect(PublicActivity::Activity.where(trackable: recurring_donation)).to be_empty
    end

    it "still cancels when logging fails" do
      recurring_donation = create_recurring_donation(stripe_status: "active")
      allow(recurring_donation).to receive(:create_activity).and_raise("boom")

      expect { recurring_donation.update!(stripe_status: "canceled") }.not_to raise_error
      expect(recurring_donation.reload).to be_canceled
    end
  end
end
