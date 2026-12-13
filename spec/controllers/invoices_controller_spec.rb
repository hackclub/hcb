# frozen_string_literal: true

require "rails_helper"

describe InvoicesController do
  include SessionSupport

  render_views

  # The invoice form partial is shared between the full page and the modal on
  # the index, so render both.
  describe "the invoice form" do
    let(:user) { create(:user) }
    let(:event) { create(:event, organizers: [user]) }

    before { create_session(user, verified: true) }

    it "renders on the new page" do
      get :new, params: { event_id: event.friendly_id }

      expect(response).to have_http_status(:ok)
    end

    it "renders in the index modal" do
      get :index, params: { event_id: event.friendly_id }

      expect(response).to have_http_status(:ok)
    end
  end

  describe "index" do
    let(:user) { create(:user) }
    let(:event) { create(:event, organizers: [user]) }

    before do
      allow_any_instance_of(Sponsor).to receive(:create_stripe_customer).and_return(true)
      allow_any_instance_of(Sponsor).to receive(:update_stripe_customer).and_return(true)
      create_session(user, verified: true)
    end

    it "links to the event's sponsors" do
      create(:invoice, sponsor: create(:sponsor, event:), event:, due_date: 30.days.from_now)

      get :index, params: { event_id: event.friendly_id }

      expect(response).to have_http_status(:ok)
      expect(response.body).to include(event_contacts_path(event))
    end
  end

  describe "create" do
    let(:user) { create(:user) }
    let(:event) { create(:event, organizers: [user]) }

    let(:valid_params) do
      {
        event_id: event.friendly_id,
        invoice: {
          due_date: 30.days.from_now.to_date.to_s,
          item_description: "Silver Sponsorship",
          item_amount: "500.00",
          sponsor_attributes: {
            name: "Raviga Capital",
            contact_email: "peter.gregory@ravigacapital.com",
            address_line1: "1 Letterman Drive",
            address_city: "San Francisco",
            address_state: "CA",
            address_postal_code: "94129",
            address_country: "US"
          }
        }
      }
    end

    before { create_session(user, verified: true) }

    # `type="email"` lets `peter.gregory@ravigacapital` through, but Sponsor's
    # server-side validation requires a TLD.
    context "when the sponsor's email is invalid" do
      let(:params) do
        valid_params.deep_merge(
          invoice: { sponsor_attributes: { contact_email: "peter.gregory@ravigacapital" } }
        )
      end

      it "re-renders the form with the error instead of reporting it" do
        expect(Rails.error).not_to receive(:report)
        expect(StripeService::Customer).not_to receive(:create)

        expect { post :create, params: params }.not_to change(Sponsor, :count)

        expect(response).to have_http_status(:unprocessable_content)
        expect(response.body).to include("Contact email does not appear to be a valid email address")
      end

      it "keeps what was already filled in" do
        post :create, params: params

        expect(response.body).to include('value="peter.gregory@ravigacapital"')
        expect(response.body).to include('value="Raviga Capital"')
        expect(response.body).to include('value="San Francisco"')
        expect(response.body).to include('value="Silver Sponsorship"')
        expect(response.body).to include('value="500.0"')
      end
    end

    context "when the due date is blank" do
      it "re-renders the form rather than raising out of Date.parse" do
        expect(Rails.error).not_to receive(:report)
        allow_any_instance_of(Sponsor).to receive(:create_stripe_customer).and_return(true)

        post :create, params: valid_params.deep_merge(invoice: { due_date: "" })

        expect(response).to have_http_status(:unprocessable_content)
        expect(response.body).to include("Due date can&#39;t be blank")
      end
    end

    context "when the amount is below the $1 minimum" do
      it "re-renders the form with the error and the sponsor's details" do
        expect(Rails.error).not_to receive(:report)
        allow_any_instance_of(Sponsor).to receive(:create_stripe_customer).and_return(true)

        post :create, params: valid_params.deep_merge(invoice: { item_amount: "0.50" })

        expect(response).to have_http_status(:unprocessable_content)
        expect(response.body).to include("Item amount must be at least $1")
        expect(response.body).to include('value="Raviga Capital"')
      end
    end
  end

  describe "activities" do
    around { |example| PublicActivity.with_tracking { example.run } }

    let(:user) { create(:user) }
    let(:event) { create(:event, organizers: [user]) }
    let(:invoice) { create(:invoice, sponsor: create(:sponsor, event:), due_date: 30.days.from_now) }

    def activities(key)
      PublicActivity::Activity.where(trackable: invoice, key:)
    end

    before do
      allow_any_instance_of(Sponsor).to receive(:create_stripe_customer).and_return(true)
      allow_any_instance_of(Invoice).to receive(:close_stripe_invoice)
    end

    describe "void" do
      it "logs one void owned by the voider" do
        create_session(user, verified: true)

        post :void, params: { invoice_id: invoice.friendly_id }

        expect(invoice.reload).to be_void_v2
        expect(activities("invoice.void").sole.owner).to eq(user)
      end
    end

    describe "manually_mark_as_paid" do
      it "logs a manual payment with the reason instead of a void" do
        create_session(user, verified: true)

        post :manually_mark_as_paid, params: { invoice_id: invoice.friendly_id, manually_marked_as_paid_reason: "Paid by check" }

        expect(invoice.reload).to be_manually_marked_as_paid
        expect(activities("invoice.void")).to be_empty
        activity = activities("invoice.manually_marked_paid").sole
        expect(activity.owner).to eq(user)
        expect(activity.parameters).to eq(reason: "Paid by check")
      end
    end

    describe "refund" do
      let(:admin) { create(:user, :make_admin) }

      before do
        invoice.update!(aasm_state: "paid_v2")
        create_session(admin, verified: true)
      end

      context "when the invoice has settled" do
        before do
          allow_any_instance_of(Invoice).to receive_messages(canonical_transactions: double(any?: true), canonical_pending_transactions: CanonicalPendingTransaction.none)
          allow(StripeService::Refund).to receive(:create)
        end

        it "logs one refund owned by the admin, with the amount refunded" do
          post :refund, params: { id: invoice.id, amount: "12.34" }

          activity = activities("invoice.refunded").sole
          expect(activity.owner).to eq(admin)
          expect(activity.parameters).to eq(amount_cents: 12_34)
        end
      end

      context "when the invoice hasn't settled" do
        it "credits the admin when the queued refund runs" do
          expect { post :refund, params: { id: invoice.id, amount: "12.34" } }
            .to have_enqueued_job(Invoice::RefundJob).with(invoice, 12_34, admin)

          allow_any_instance_of(Invoice).to receive_messages(canonical_transactions: double(any?: true), canonical_pending_transactions: CanonicalPendingTransaction.none)
          allow(StripeService::Refund).to receive(:create)

          Invoice::RefundJob.perform_now(invoice, 12_34, admin)

          activity = activities("invoice.refunded").sole
          expect(activity.owner).to eq(admin)
          expect(activity.parameters).to eq(amount_cents: 12_34)
        end
      end
    end
  end

end
