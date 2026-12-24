# frozen_string_literal: true

require "rails_helper"

RSpec.describe Donation, type: :model do
  include ActiveJob::TestHelper
  include DonationSupport

  before do
    stub_donation_payment_intent_creation
  end

  it "is valid" do
    donation = create(:donation)
    expect(donation).to be_valid
  end

  it "refreshes the ledger item's memo when the donor's details change" do
    donation = create(:donation, name: "Old Name")
    item = create(:ledger_item, linked_object: donation)
    item.refresh!
    expect(item.memo).to eq("Donation from Old Name")

    donation.update!(name: "New Name")
    expect(item.reload.memo).to eq("Donation from New Name")

    donation.update!(anonymous: true)
    expect(item.reload.memo).to eq("Donation from Anonymous Donor")
  end

  it "sends the correct payment notification for each succeeded donation" do
    event = create(:event)

    expect do
      donation = create(:donation, event:)
      donation.status = "succeeded"
      donation.save
    end.to have_enqueued_mail(DonationMailer, :first_donation_notification).once

    expect do
      donation2 = create(:donation, event:)
      donation2.status = "succeeded"
      donation2.save
    end.to have_enqueued_mail(DonationMailer, :notification).once

    expect do
      donation3 = create(:donation, event:)
      donation3.message = "Happy hacking!"
      donation3.status = "succeeded"
      donation3.save
    end.to have_enqueued_mail(DonationMailer, :notification).once
  end

  it "does not send multiple email notifications" do
    event = create(:event)

    expect do
      donation = create(:donation, event:)
      donation.status = "succeeded"
      donation.save

      donation.status = "succeeded"
      donation.save
    end.to have_enqueued_mail(DonationMailer, :first_donation_notification).once
  end

  it "does not send email notifications for non-succeeded donations" do
    event = create(:event)

    expect do
      donation = create(:donation, event:, name: "John Appleseed", email: "john@hackclub.com")
    end.not_to have_enqueued_mail(DonationMailer, :first_donation_notification)
  end

  describe "activities" do
    around { |example| PublicActivity.with_tracking { example.run } }

    it "logs a refund owned by the refunder, with the amount refunded" do
      admin = create(:user, :make_admin)
      donation = create(:donation, aasm_state: "deposited")

      donation.mark_refunded!(admin, 5_00)

      activity = PublicActivity::Activity.find_by!(trackable: donation, key: "donation.refunded")
      expect(activity.owner).to eq(admin)
      expect(activity.parameters).to eq(amount_cents: 5_00)
      expect(activity.event_id).to eq(donation.event.id)
      expect(activity.recipient).to be_nil
    end

    it "logs an ownerless refund when there's no refunder (Stripe webhook)" do
      donation = create(:donation, aasm_state: "in_transit")

      donation.mark_refunded!

      activity = PublicActivity::Activity.find_by!(trackable: donation, key: "donation.refunded")
      expect(activity.owner).to be_nil
      expect(activity.parameters).to eq({})
    end
  end

end
