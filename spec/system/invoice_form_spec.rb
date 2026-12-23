# frozen_string_literal: true

require "rails_helper"

# Continue enables and clicks the step-2 tab through the controller's target,
# not a document-wide id lookup that other elements on the page could match.
RSpec.describe "Creating an invoice", type: :system do
  let_it_be(:user) { create(:user) }
  let_it_be(:event) do
    create(:event, organizers: [user]).tap { |event| event.organizer_positions.update_all(first_time: false) }
  end

  before do
    # Creating a sponsor makes a Stripe customer.
    allow_any_instance_of(Sponsor).to receive(:create_stripe_customer).and_return(true)
    sign_in(user)
  end

  # The form's country select holds codes, and the factory's country name would leave it invalid.
  let!(:sponsor) { create(:sponsor, event:, address_country: "US") }

  it "moves to the invoice details step when Continue is clicked" do
    visit new_event_invoice_path(event)

    select sponsor.name, from: "invoice_sponsor_id"
    click_on "Continue"

    expect(page).to have_field("Amount")
  end
end
