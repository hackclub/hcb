# frozen_string_literal: true

require "rails_helper"

RSpec.describe RecurringDonationsController do
  render_views

  def sign_in_verified(user)
    user_session = User::Session.create!(
      user:,
      verified: true,
      session_token: SecureRandom.urlsafe_base64,
      expiration_at: 7.days.from_now,
    )
    cookies.encrypted[:session_token] = {
      value: user_session.session_token,
      expires: User::Session::MAX_SESSION_DURATION.from_now,
      httponly: true,
    }
    user
  end

  describe "GET #finished" do
    let(:event) { create(:event) }
    let(:recurring_donation) do
      RecurringDonation.create!(
        event:,
        name: "Donor",
        email: "donor@example.com",
        amount: 10_00,
        stripe_subscription_id: SecureRandom.hex,
        stripe_status: "active",
        stripe_current_period_end: 1.month.from_now,
      )
    end

    def visit_finished
      get :finished, params: { event_id: event.slug, id: recurring_donation.hashid }
    end

    it "points signed-out donors at their recurring donations, through sign in" do
      visit_finished

      expect(response).to have_http_status(:ok)
      expect(response.body).to include(%(href="#{my_recurring_donations_path}"))
      expect(response.body).to include("signing in to HCB")
    end

    it "links a signed-in donor straight to their donation, even before Stripe's webhook marks it active" do
      recurring_donation.update_column(:stripe_status, "incomplete")
      sign_in_verified(create(:user, email: "donor@example.com"))

      visit_finished

      expect(response.body).to include(%(href="#{recurring_donation_path(recurring_donation.url_hash)}"))
      expect(response.body).to include(%(href="#{my_recurring_donations_path}"))
      expect(response.body).not_to include("signing in to HCB")
    end

    it "never reveals the manage link to someone signed in with a different email" do
      sign_in_verified(create(:user, email: "someone-else@example.com"))

      visit_finished

      expect(response.body).not_to include(recurring_donation.url_hash)
      expect(response.body).not_to include(%(href="#{my_recurring_donations_path}"))
      expect(response.body).to include("link in your receipt")
    end

    it "never reveals the manage link to signed-out visitors" do
      visit_finished

      expect(response.body).not_to include(recurring_donation.url_hash)
    end
  end
end
