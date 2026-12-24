# frozen_string_literal: true

require "rails_helper"

RSpec.describe "public_activity/donation/_paid" do
  let(:event) { create(:event, name: "Hack Club HQ") }
  let(:anonymous) { false }
  let(:recurring_donation) do
    RecurringDonation.create!(
      event:,
      name: "Jane Donor",
      email: "jane@example.com",
      amount: 25_00,
      anonymous:,
      stripe_subscription_id: "sub_test",
      stripe_customer_id: "cus_test",
      stripe_status: "active"
    )
  end

  before { def view.current_user = nil }

  def create_recurring_payment
    recurring_donation.donations.create!(event:, amount: 25_00, aasm_state: :in_transit, anonymous:)
  end

  def activity_for(donation, parameters: {})
    PublicActivity::Activity.create!(trackable: donation, key: "donation.paid", owner: nil, event_id: event.id, parameters:)
  end

  def render_activity(activity, current_user: nil)
    render partial: "public_activity/donation/paid", locals: { activity:, p: {}, current_user: }
    Nokogiri::HTML(rendered).text.squish
  end

  it "says the donor started a monthly donation on the first payment" do
    activity = activity_for(create_recurring_payment, parameters: { first_recurring_payment: true })

    expect(render_activity(activity)).to include("Jane Donor started donating $25.00/month to Hack Club HQ")
  end

  it "says a later monthly payment came in" do
    activity = activity_for(create_recurring_payment)

    expect(render_activity(activity)).to include("Jane Donor's monthly donation of $25.00 to Hack Club HQ came in")
  end

  it "keeps the one-off wording for one-off donations" do
    allow_any_instance_of(Donation).to receive(:create_stripe_payment_intent)
    donation = create(:donation, event:, name: "Sam Donor", amount: 10_00)

    expect(render_activity(activity_for(donation))).to include("Sam Donor donated $10.00 to Hack Club HQ")
  end

  it "doesn't query for each row in a preloaded feed" do
    3.times { |i| activity_for(create_recurring_payment, parameters: i.zero? ? { first_recurring_payment: true } : {}) }
    activities = PublicActivity::Activity.where(key: "donation.paid").preloaded_for_feed.to_a
    render_activity(activities.first)

    queries = []
    callback = ->(*, payload) { queries << payload[:sql] unless payload[:name] == "SCHEMA" || payload[:cached] }
    ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
      activities.drop(1).each { |activity| render_activity(activity) }
    end

    expect(queries).to be_empty
  end

  context "when the donor is anonymous" do
    let(:anonymous) { true }

    it "hides them outside the organization and when there's no viewer" do
      activity = activity_for(create_recurring_payment, parameters: { first_recurring_payment: true })

      expect(render_activity(activity, current_user: create(:user))).to include("Anonymous started donating")
      expect(render_activity(activity)).not_to include("Jane Donor")
    end

    it "shows them to the organization's members" do
      organizer = create(:user)
      create(:organizer_position, user: organizer, event:)
      activity = activity_for(create_recurring_payment)

      expect(render_activity(activity, current_user: organizer)).to include("Jane Donor's monthly donation")
    end
  end
end
