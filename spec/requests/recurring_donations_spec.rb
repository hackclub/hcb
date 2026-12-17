# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Recurring donations", type: :request do
  include ActionView::RecordIdentifier

  let(:recurring_donation) do
    RecurringDonation.create!(
      event: create(:event),
      name: "Jane Smith",
      email: "jane@example.com",
      amount: 10_00,
      stripe_subscription_id: "sub_test",
      stripe_current_period_end: 1.month.from_now,
      stripe_customer_id: "cus_test",
      stripe_status: "active",
      last4: "1111"
    )
  end

  def sign_in_with(user)
    session = create(:user_session, user:, expiration_at: 1.hour.from_now)
    allow_any_instance_of(SessionsHelper).to receive(:find_current_session).and_return(session)
  end

  describe "GET /recurring/:id after Stripe confirms a new payment method" do
    before do
      allow(StripeService::SetupIntent).to receive(:retrieve).and_return(
        Stripe::SetupIntent.construct_from(
          id: "seti_test",
          object: "setup_intent",
          payment_method: { id: "pm_test", object: "payment_method", card: { last4: "4242" } }
        )
      )
    end

    def return_from_stripe
      get recurring_donation_path(recurring_donation.url_hash, setup_intent: "seti_test", redirect_status: "succeeded")
    end

    it "shows the new card and confirms the update" do
      return_from_stripe

      expect(response).to redirect_to(recurring_donation_path(recurring_donation.url_hash))
      expect(flash[:success]).to eq("Your payment details have been updated.")
      expect(recurring_donation.reload.last4).to eq("4242")
    end

    context "when the donation has been canceled" do
      before { recurring_donation.update!(stripe_status: "canceled") }

      it "keeps the old card and explains that nothing changed" do
        return_from_stripe

        expect(response).to redirect_to(recurring_donation_path(recurring_donation.url_hash))
        expect(flash[:success]).to be_nil
        expect(flash[:error]).to eq("This donation has been canceled, so your payment details weren't updated.")
        expect(recurring_donation.reload.last4).to eq("1111")
      end
    end
  end

  describe "GET /recurring/:id in the admin popover" do
    def get_frame(**params)
      get recurring_donation_path(recurring_donation.url_hash, frame: true, **params),
          headers: { "Turbo-Frame" => dom_id(recurring_donation) }
    end

    it "renders just the frame, with the donor's email, for admins" do
      sign_in_with create(:user, :make_admin)

      get_frame

      expect(response).to have_http_status(:ok)
      expect(response.body).to include(%(<turbo-frame id="#{dom_id(recurring_donation)}"))
      expect(response.body).to include("jane@example.com")
      expect(response.body).to include("Next donation on")
      expect(response.body).to include("Cancel donation")
      expect(response.body).not_to include("<html")
    end

    it "shows the cancellation date and no cancel button for a canceled donation" do
      recurring_donation.update!(stripe_status: "canceled", canceled_at: Time.zone.local(2026, 3, 4))
      sign_in_with create(:user, :make_admin)

      get_frame

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("Canceled on")
      expect(response.body).not_to include("Next donation on")
      expect(response.body).not_to include("Cancel donation")
    end

    it "follows the Stripe redirect instead of rendering the frame after a payment method change" do
      allow(StripeService::SetupIntent).to receive(:retrieve).and_return(
        Stripe::SetupIntent.construct_from(
          id: "seti_test",
          object: "setup_intent",
          payment_method: { id: "pm_test", object: "payment_method", card: { last4: "4242" } }
        )
      )
      sign_in_with create(:user, :make_admin)

      get_frame(setup_intent: "seti_test", redirect_status: "succeeded")

      expect(response).to redirect_to(recurring_donation_path(recurring_donation.url_hash))
      expect(recurring_donation.reload.last4).to eq("4242")
    end

    it "shows signed-in non-admins the normal page" do
      sign_in_with create(:user)

      get_frame

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("<html")
      expect(response.body).not_to include("jane@example.com")
    end

    it "shows signed-out visitors the normal page" do
      get_frame

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("<html")
      expect(response.body).not_to include("jane@example.com")
    end
  end

  describe "GET finished" do
    def finish
      get finished_event_recurring_donation_path(recurring_donation.event, recurring_donation)
    end

    # What `create` leaves in the donor's browser. Creating a monthly donation
    # for real means standing up a whole Stripe subscription.
    def as_the_donor_who_started(donation)
      jar = ActionDispatch::Request.new(Rails.application.env_config.deep_dup).cookie_jar
      jar.encrypted[:donation_redirect] = "RecurringDonation/#{donation.id}"
      cookies[:donation_redirect] = jar[:donation_redirect]
    end

    it "shows HCB's page" do
      finish

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("has been started")
    end

    context "when the organization redirects its donors" do
      before { recurring_donation.event.config.update!(donation_redirect_url: "https://example.com/thanks") }

      it "sends the donor to the organization's page" do
        as_the_donor_who_started(recurring_donation)
        finish

        expect(response).to have_http_status(:found)
        expect(response.location).to start_with("https://example.com/thanks?donation_token=")
      end

      it "shows HCB's page to anyone else who opens the link, which can be guessed" do
        finish

        expect(response).to have_http_status(:ok)
        expect(response.body).to include("has been started")
      end

      it "doesn't accept another donation's cookie" do
        as_the_donor_who_started(RecurringDonation.new(id: recurring_donation.id + 1))
        finish

        expect(response).to have_http_status(:ok)
      end
    end
  end

  describe "restarting a canceled donation" do
    let(:recurring_donation) { create(:recurring_donation, :canceled) }

    def sign_in(user)
      user_session = create(:user_session, user:, verified: true, expiration_at: 1.hour.from_now)

      allow_any_instance_of(SessionsHelper)
        .to receive(:find_current_session)
        .and_return(user_session)
    end

    describe "POST restart" do
      let(:restart) { instance_double(RecurringDonationService::Restart) }

      before do
        allow(RecurringDonationService::Restart).to receive(:new).with(recurring_donation).and_return(restart)
      end

      it "takes admins to the restarted donation" do
        sign_in(create(:user, :make_admin))
        restarted = create(:recurring_donation, event: recurring_donation.event)
        allow(restart).to receive(:run).and_return(restarted)

        post restart_recurring_donation_path(recurring_donation.url_hash)

        expect(response).to redirect_to(recurring_donation_path(restarted.url_hash))
        expect(flash[:success]).to eq("This donation has been restarted and the first month has been charged.")
      end

      it "shows admins why a restart failed" do
        sign_in(create(:user, :make_admin))
        allow(restart).to receive(:run).and_raise(Stripe::CardError.new("Your card was declined.", nil))

        post restart_recurring_donation_path(recurring_donation.url_hash)

        expect(response).to redirect_to(recurring_donation_path(recurring_donation.url_hash))
        expect(flash[:error]).to eq("This donation couldn't be restarted: Your card was declined.")
      end

      it "doesn't let donors restart their own donation" do
        post restart_recurring_donation_path(recurring_donation.url_hash)

        expect(RecurringDonationService::Restart).not_to have_received(:new)
        expect(flash[:error]).to eq("You are not authorized to perform this action.")
      end
    end

    describe "GET show" do
      it "shows admins the restart button on a canceled donation" do
        sign_in(create(:user, :make_admin))

        get recurring_donation_path(recurring_donation.url_hash)

        expect(response.body).to include("Restart donation")
      end

      it "hides the restart button from donors" do
        get recurring_donation_path(recurring_donation.url_hash)

        expect(response).to have_http_status(:ok)
        expect(response.body).not_to include("Restart donation")
      end
    end

    describe "GET /admin/recurring_donations" do
      it "offers to restart canceled donations and cancel active ones" do
        sign_in(create(:user, :make_admin))
        active = create(:recurring_donation, event: recurring_donation.event)

        get recurring_donations_admin_index_path

        expect(response.body).to include(restart_recurring_donation_path(recurring_donation.url_hash))
        expect(response.body).to include(cancel_recurring_donation_path(active.url_hash))
        expect(response.body).not_to include(restart_recurring_donation_path(active.url_hash))
      end
    end
  end
end
