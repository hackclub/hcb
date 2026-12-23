# frozen_string_literal: true

require "rails_helper"

RSpec.describe "public_activity/recurring_donation/_canceled" do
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
      stripe_status: "canceled"
    )
  end
  let(:activity) { PublicActivity::Activity.create!(trackable: recurring_donation, key: "recurring_donation.canceled", owner: nil, event_id: event.id) }

  before { def view.current_user = nil }

  def render_activity(current_user:)
    render partial: "public_activity/recurring_donation/canceled", locals: { activity:, p: {}, current_user: }
    Nokogiri::HTML(rendered).text.squish
  end

  it "says whose monthly donation was canceled" do
    expect(render_activity(current_user: nil)).to include("Jane Donor's monthly donation of $25.00 to Hack Club HQ was canceled")
  end

  it "links to the organization's donations page" do
    render_activity(current_user: nil)

    expect(rendered).to include(event_donation_overview_path(event))
  end

  context "when the donor is anonymous" do
    let(:anonymous) { true }

    it "hides them outside the organization and when there's no viewer" do
      expect(render_activity(current_user: create(:user))).to include("Anonymous's monthly donation")
      expect(render_activity(current_user: nil)).not_to include("Jane Donor")
    end

    it "shows them to the organization's members" do
      organizer = create(:user)
      create(:organizer_position, user: organizer, event:)

      expect(render_activity(current_user: organizer)).to include("Jane Donor's monthly donation")
    end
  end
end
