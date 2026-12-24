# frozen_string_literal: true

require "rails_helper"

RSpec.describe "public_activity/donation/_refunded" do
  include DonationSupport

  let(:admin) { create(:user, :make_admin, full_name: "Ada Admin") }
  let(:event) { create(:event) }
  # Its amount comes from the stubbed payment intent ($12.34).
  let(:donation) { create(:donation, event:, name: "Jane Donor", anonymous: true) }

  before do
    stub_donation_payment_intent_creation
    def view.current_user = nil
  end

  def render_activity(activity, current_user:)
    render partial: "public_activity/donation/refunded", locals: { activity:, p: {}, current_user: }
    Nokogiri::HTML(rendered).text.squish
  end

  it "shows the admin and the amount refunded" do
    activity = PublicActivity::Activity.create!(trackable: donation, key: "donation.refunded", owner: admin, parameters: { amount_cents: 25_00 })

    text = render_activity(activity, current_user: nil)

    expect(text).to include("Ada Admin")
    expect(text).to include("refunded $25.00 of Anonymous's $12.34 donation")
  end

  it "says the donation was refunded when Stripe refunded it" do
    activity = PublicActivity::Activity.create!(trackable: donation, key: "donation.refunded", owner: nil)

    expect(render_activity(activity, current_user: nil)).to include("Anonymous's $12.34 donation to #{event.name} was refunded")
  end

  it "keeps anonymous donors anonymous outside the organization" do
    activity = PublicActivity::Activity.create!(trackable: donation, key: "donation.refunded", owner: nil)

    expect(render_activity(activity, current_user: create(:user))).not_to include("Jane Donor")
  end

  it "shows anonymous donors to the organization's members" do
    organizer = create(:user)
    create(:organizer_position, user: organizer, event:)
    activity = PublicActivity::Activity.create!(trackable: donation, key: "donation.refunded", owner: nil)

    expect(render_activity(activity, current_user: organizer)).to include("Jane Donor")
  end
end
