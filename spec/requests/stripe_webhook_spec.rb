# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Stripe Webhook", type: :request do
  let(:webhook_secret) { "whsec_test_stripe_webhook_secret" }
  let(:payload) do
    {
      id: "evt_test",
      object: "event",
      type: "charge.updated",
      data: { object: { id: "ch_test", metadata: {} } }
    }.to_json
  end

  around do |example|
    original = ENV["STRIPE__TEST__WEBHOOK_SIGNING_SECRETS__PRIMARY"]
    ENV["STRIPE__TEST__WEBHOOK_SIGNING_SECRETS__PRIMARY"] = webhook_secret
    example.run
  ensure
    ENV["STRIPE__TEST__WEBHOOK_SIGNING_SECRETS__PRIMARY"] = original
  end

  def stripe_signature(body, timestamp: Time.now)
    signature = Stripe::Webhook::Signature.compute_signature(timestamp, body, webhook_secret)
    Stripe::Webhook::Signature.generate_header(timestamp, signature)
  end

  describe "POST /stripe/webhook" do
    context "with a valid Stripe signature" do
      it "returns 204" do
        post "/stripe/webhook",
             params: payload,
             headers: { "Stripe-Signature" => stripe_signature(payload), "Content-Type" => "application/json" }

        expect(response).to have_http_status(:no_content)
      end
    end

    context "with an event type HCB doesn't handle" do
      let(:payload) do
        { id: "evt_test", object: "event", type: "customer.created", data: { object: { id: "cus_test" } } }.to_json
      end

      it "returns 200 so Stripe doesn't retry it" do
        post "/stripe/webhook",
             params: payload,
             headers: { "Stripe-Signature" => stripe_signature(payload), "Content-Type" => "application/json" }

        expect(response).to have_http_status(:ok)
      end
    end

    context "when the event's handler raises a NoMethodError" do
      before { allow_any_instance_of(StripeController).to receive(:handle_charge_updated).and_raise(NoMethodError) }

      it "doesn't respond with success, so Stripe retries the event" do
        expect do
          post "/stripe/webhook",
               params: payload,
               headers: { "Stripe-Signature" => stripe_signature(payload), "Content-Type" => "application/json" }
        end.to raise_error(NoMethodError)
      end
    end

    context "with an issuing_card.updated event for a card HCB doesn't have" do
      let(:payload) do
        { id: "evt_test", object: "event", type: "issuing_card.updated", data: { object: { id: "ic_unknown", object: "issuing.card" } } }.to_json
      end

      it "returns 204 without syncing anything" do
        post "/stripe/webhook",
             params: payload,
             headers: { "Stripe-Signature" => stripe_signature(payload), "Content-Type" => "application/json" }

        expect(response).to have_http_status(:no_content)
      end
    end

    context "with an issuing_card.updated event for a card in the mail" do
      let!(:stripe_card) { create(:stripe_card, :with_stripe_id, :physical, stripe_status: "inactive") }
      let(:payload) do
        { id: "evt_test", object: "event", type: "issuing_card.updated", data: { object: { id: stripe_card.stripe_id, object: "issuing.card" } } }.to_json
      end

      it "stores the card's shipping progress" do
        allow(Stripe::Issuing::Card).to receive(:retrieve).with(id: stripe_card.stripe_id).and_return(
          Stripe::Issuing::Card.construct_from(
            id: stripe_card.stripe_id, brand: "Visa", exp_month: 2, exp_year: 2030, last4: "9876",
            status: "inactive", type: "physical", personalization_design: nil,
            shipping: {
              status: "shipped", eta: Time.utc(2026, 12, 21).to_i, carrier: "usps", tracking_number: "9400111899223197428490",
              name: "Riley", address: { line1: "15 Falls Rd", line2: nil, city: "Shelburne", state: "VT", postal_code: "05482", country: "US" }
            },
            spending_controls: { spending_limits: [] },
            replacement_for: nil
          )
        )

        post "/stripe/webhook",
             params: payload,
             headers: { "Stripe-Signature" => stripe_signature(payload), "Content-Type" => "application/json" }

        expect(response).to have_http_status(:ok)
        expect(stripe_card.reload).to have_attributes(
          stripe_shipping_status: "shipped",
          stripe_shipping_eta: Time.utc(2026, 12, 21),
          stripe_shipping_carrier: "usps",
          stripe_shipping_tracking_number: "9400111899223197428490"
        )
      end
    end

    context "with an issuing_personalization_design.rejected event" do
      let(:event) { create(:event) }
      let!(:design) do
        StripeCard::PersonalizationDesign.create!(event:, stripe_id: "pd_test", color: "black", stripe_status: "review")
      end
      let(:rejection_reasons) { { card_logo: nil, carrier_text: ["other"] } }
      let(:payload) do
        {
          id: "evt_test",
          object: "event",
          type: "issuing_personalization_design.rejected",
          data: { object: { id: "pd_test", object: "issuing.personalization_design", rejection_reasons: } }
        }.to_json
      end

      before do
        event.stripe_card_logo.attach(io: File.open(Rails.root.join("spec/fixtures/files/receipt.png")), filename: "logo.png")
        allow(StripeService::Issuing::PersonalizationDesign).to receive(:retrieve).and_return(
          Stripe::Issuing::PersonalizationDesign.construct_from(
            id: "pd_test", status: "rejected", carrier_text: nil, physical_bundle: nil, name: "Test design", card_logo: nil
          )
        )
      end

      def post_webhook
        post "/stripe/webhook",
             params: payload,
             headers: { "Stripe-Signature" => stripe_signature(payload), "Content-Type" => "application/json" }
      end

      context "when only the carrier text was rejected" do
        it "keeps the logo and doesn't send the logo rejection email" do
          expect { post_webhook }.not_to have_enqueued_mail(StripeCard::PersonalizationDesignMailer, :design_rejected)

          expect(response).to have_http_status(:no_content)
          expect(event.reload.stripe_card_logo).to be_attached
        end
      end

      context "when the logo was rejected" do
        let(:rejection_reasons) { { card_logo: ["geographic_location"], carrier_text: nil } }

        it "removes the logo and emails the organization why" do
          expect { post_webhook }.to have_enqueued_mail(StripeCard::PersonalizationDesignMailer, :design_rejected)

          expect(event.reload.stripe_card_logo).not_to be_attached
        end
      end
    end

    context "with an invalid Stripe signature" do
      it "returns 400 and does not process the webhook" do
        expect(StripeController.private_method_defined?(:handle_charge_updated)).to be(true)
        expect_any_instance_of(StripeController).not_to receive(:handle_charge_updated)

        post "/stripe/webhook",
             params: payload,
             headers: { "Stripe-Signature" => "t=1234567890,v1=invalidsignature", "Content-Type" => "application/json" }

        expect(response).to have_http_status(:bad_request)
      end
    end

    context "with an issuing_authorization.request event" do
      let(:event) { create(:event) }
      let(:stripe_card) { create(:stripe_card, :with_stripe_id, event:) }
      let(:authorization) { build(:stripe_authorization, card: { id: stripe_card.stripe_id }) }
      let(:payload) do
        {
          id: "evt_test",
          object: "event",
          type: "issuing_authorization.request",
          data: { object: authorization }
        }.to_json
      end

      def post_webhook
        post "/stripe/webhook",
             params: payload,
             headers: { "Stripe-Signature" => stripe_signature(payload), "Content-Type" => "application/json" }
      end

      it "responds with the metadata to set on a declined authorization" do
        post_webhook

        expect(response).to have_http_status(:ok)
        expect(response.parsed_body).to eq(
          "approved" => false,
          "metadata" => {
            "current_balance_available" => "0",
            "declined_reason"           => "inadequate_balance"
          }
        )
      end

      it "responds with the metadata to set on an approved authorization" do
        create(:canonical_pending_transaction, amount_cents: 1000, event:, fronted: true)

        post_webhook

        expect(response).to have_http_status(:ok)
        expect(response.parsed_body).to eq(
          "approved" => true,
          "metadata" => { "current_balance_available" => "1000" }
        )
      end
    end

    context "with a setup_intent.succeeded event for a recurring donation" do
      let_it_be(:recurring_donation) do
        RecurringDonation.create!(
          event: create(:event),
          name: "Jane Smith",
          email: "jane@example.com",
          amount: 10_00,
          stripe_subscription_id: "sub_test",
          stripe_customer_id: "cus_test"
        )
      end
      let(:payload) do
        {
          id: "evt_test",
          object: "event",
          type: "setup_intent.succeeded",
          data: {
            object: {
              id: "seti_test",
              object: "setup_intent",
              payment_method: "pm_test",
              metadata: { recurring_donation_id: recurring_donation.id.to_s }
            }
          }
        }.to_json
      end

      def post_webhook
        post "/stripe/webhook",
             params: payload,
             headers: { "Stripe-Signature" => stripe_signature(payload), "Content-Type" => "application/json" }
      end

      def build_subscription(status:, last4: "1111")
        Stripe::Subscription.construct_from(
          id: "sub_test",
          status:,
          customer: "cus_test",
          current_period_end: 1.month.from_now.to_i,
          canceled_at: nil,
          latest_invoice: nil,
          default_payment_method: { id: "pm_default", object: "payment_method", card: { last4: } }
        )
      end

      %w[canceled incomplete_expired].each do |status|
        context "when the subscription is #{status}" do
          before do
            allow(StripeService::Subscription).to receive(:retrieve).and_return(build_subscription(status:))
            allow(StripeService::Subscription).to receive(:update)
          end

          it "responds successfully without changing the subscription's payment method" do
            post_webhook

            expect(response).to have_http_status(:no_content)
            expect(StripeService::Subscription).not_to have_received(:update)
          end

          it "doesn't tell the donor their payment method changed" do
            expect { post_webhook }.not_to have_enqueued_mail(RecurringDonationMailer, :payment_method_changed)
          end
        end
      end

      %w[active past_due].each do |status|
        context "when the subscription is #{status}" do
          before do
            subscription = build_subscription(status:, last4: "1111")
            allow(StripeService::Subscription).to receive(:retrieve) { subscription }
            allow(StripeService::Subscription).to receive(:update) do
              subscription = build_subscription(status:, last4: "4242")
            end
          end

          it "makes the payment method the subscription's default and tells the donor" do
            expect { post_webhook }.to have_enqueued_mail(RecurringDonationMailer, :payment_method_changed)

            expect(response).to have_http_status(:no_content)
            expect(StripeService::Subscription).to have_received(:update).with("sub_test", default_payment_method: "pm_test")
          end

          it "records the new card on the donation" do
            post_webhook

            expect(recurring_donation.reload.last4).to eq("4242")
          end
        end
      end
    end

    context "with a charge.refunded event" do
      include DonationSupport

      around { |example| PublicActivity.with_tracking { example.run } }

      before { allow(StripeService::Topup).to receive(:create) }

      def post_charge_refunded(charge)
        body = { id: "evt_test", object: "event", type: "charge.refunded", data: { object: { amount_refunded: 12_34 }.merge(charge) } }.to_json

        post "/stripe/webhook",
             params: body,
             headers: { "Stripe-Signature" => stripe_signature(body), "Content-Type" => "application/json" }
      end

      context "for a donation" do
        before { stub_donation_payment_intent_creation }

        let(:donation) { create(:donation, aasm_state: "deposited") }

        def refunds = PublicActivity::Activity.where(trackable: donation, key: "donation.refunded")

        it "logs an ownerless refund when the refund was made outside HCB" do
          post_charge_refunded(id: "ch_test", payment_intent: donation.stripe_payment_intent_id)

          expect(donation.reload).to be_refunded
          activity = refunds.sole
          expect(activity.owner).to be_nil
          expect(activity.parameters).to eq({})
        end

        it "doesn't log a second refund when HCB already refunded it" do
          donation.mark_refunded!(create(:user, :make_admin), 12_34)

          expect { post_charge_refunded(id: "ch_test", payment_intent: donation.stripe_payment_intent_id) }.not_to change { refunds.count }.from(1)
        end
      end

      context "for an invoice" do
        before { allow_any_instance_of(Sponsor).to receive(:create_stripe_customer).and_return(true) }

        let(:invoice) { create(:invoice, aasm_state: "paid_v2", stripe_charge_id: "ch_invoice", due_date: 30.days.from_now) }

        def refunds = PublicActivity::Activity.where(trackable: invoice, key: "invoice.refunded")

        it "logs an ownerless refund when the refund was made outside HCB" do
          post_charge_refunded(id: invoice.stripe_charge_id, payment_intent: nil)

          expect(invoice.reload).to be_refunded_v2
          expect(refunds.sole.owner).to be_nil
        end

        it "doesn't log a second refund when HCB already refunded it" do
          invoice.mark_refunded!(create(:user, :make_admin), 12_34)

          expect { post_charge_refunded(id: invoice.stripe_charge_id, payment_intent: nil) }.not_to change { refunds.count }.from(1)
        end
      end
    end

    context "with a customer.subscription event for a recurring donation" do
      around { |example| PublicActivity.with_tracking { example.run } }

      let!(:recurring_donation) do
        RecurringDonation.create!(
          event: create(:event),
          name: "Jane Smith",
          email: "jane@example.com",
          amount: 10_00,
          stripe_subscription_id: "sub_test",
          stripe_customer_id: "cus_test",
          stripe_status: "active"
        )
      end
      let(:stripe_status) { "canceled" }

      before do
        allow(StripeService::Subscription).to receive(:retrieve) do
          Stripe::Subscription.construct_from(
            id: "sub_test",
            status: stripe_status,
            customer: "cus_test",
            current_period_end: 1.month.from_now.to_i,
            canceled_at: Time.current.to_i,
            latest_invoice: nil,
            default_payment_method: nil
          )
        end
      end

      def post_subscription_event(type)
        body = { id: "evt_test", object: "event", type:, data: { object: { id: "sub_test", object: "subscription" } } }.to_json

        post "/stripe/webhook",
             params: body,
             headers: { "Stripe-Signature" => stripe_signature(body), "Content-Type" => "application/json" }
      end

      def cancellations = PublicActivity::Activity.where(trackable: recurring_donation, key: "recurring_donation.canceled")

      it "logs one ownerless cancellation when Stripe ends the subscription" do
        post_subscription_event("customer.subscription.deleted")

        expect(recurring_donation.reload).to be_canceled
        expect(cancellations.sole).to have_attributes(owner: nil, event_id: recurring_donation.event_id)
      end

      it "logs one cancellation when staff cancel it in the Stripe dashboard" do
        post_subscription_event("customer.subscription.updated")

        expect(cancellations.count).to eq(1)
      end

      it "doesn't log again when Stripe repeats the event" do
        post_subscription_event("customer.subscription.updated")
        post_subscription_event("customer.subscription.deleted")
        post_subscription_event("customer.subscription.deleted")

        expect(cancellations.count).to eq(1)
      end

      context "when the first payment never went through" do
        before { recurring_donation.update!(stripe_status: "incomplete") }

        it "doesn't log the cancellation" do
          post_subscription_event("customer.subscription.deleted")

          expect(recurring_donation.reload).to be_canceled
          expect(PublicActivity::Activity.where(trackable: recurring_donation)).to be_empty
        end
      end
    end

    context "with no Stripe signature" do
      it "returns 400 and does not process the webhook" do
        expect(StripeController.private_method_defined?(:handle_charge_updated)).to be(true)
        expect_any_instance_of(StripeController).not_to receive(:handle_charge_updated)

        post "/stripe/webhook",
             params: payload,
             headers: { "Content-Type" => "application/json" }

        expect(response).to have_http_status(:bad_request)
      end
    end
  end
end
