# frozen_string_literal: true

require "rails_helper"

RSpec.describe Api::V4::StripeCardsController do
  render_views

  let(:event) { create(:event) }
  let(:cardholder) { create(:user) }
  let(:manager) { create(:user) }
  let(:card) do
    create(:stripe_card, :with_stripe_id, event:, stripe_cardholder: create(:stripe_cardholder, user: cardholder), initially_activated: true)
  end

  before do
    create(:organizer_position, user: cardholder, event:, role: :member)
    create(:organizer_position, user: manager, event:, role: :manager)

    allow(StripeService::Issuing::Card).to receive(:update) { |_id, status:| @stripe_status = status.to_s }
    allow_any_instance_of(StripeCard).to receive(:sync_from_stripe!) { |c| c.stripe_status = @stripe_status }
  end

  def sign_in(user)
    request.headers["Authorization"] = "Bearer #{create(:api_token, user:).plaintext_token}"
  end

  def freeze_card(by:)
    card.update!(stripe_status: "inactive", last_frozen_by: by)
  end

  # The deprecated route and the dedicated one must answer alike
  {
    "PATCH #update"  => ->(status, _action) { patch :update, params: { id: card.public_id, status:, format: :json } },
    "dedicated POST" => ->(_status, action) { post action, params: { id: card.public_id, format: :json } },
  }.each do |route, send_request|
    describe "freezing and defrosting via #{route}" do
      define_method(:freeze_request) { instance_exec("frozen", :freeze, &send_request) }
      define_method(:defrost_request) { instance_exec("active", :defrost, &send_request) }

      it "doesn't let a cardholder defrost a card their manager froze" do
        freeze_card(by: manager)
        sign_in(cardholder)

        defrost_request

        expect(response).to have_http_status(:forbidden)
        expect(card.reload).to be_frozen
        expect(StripeService::Issuing::Card).not_to have_received(:update)
      end

      it "doesn't let a cardholder defrost a card in a financially frozen organization" do
        freeze_card(by: cardholder)
        event.update!(financially_frozen: true)
        sign_in(cardholder)

        defrost_request

        expect(response).to have_http_status(:forbidden)
        expect(card.reload).to be_frozen
      end

      it "lets a cardholder freeze their card and defrost it again" do
        sign_in(cardholder)

        freeze_request
        expect(response).to have_http_status(:ok)
        expect(card.reload).to be_frozen
        expect(card.last_frozen_by).to eq(cardholder)

        defrost_request
        expect(response).to have_http_status(:ok)
        expect(card.reload).to be_active
      end

      it "lets a manager defrost a card the cardholder froze" do
        freeze_card(by: cardholder)
        sign_in(manager)

        defrost_request

        expect(response).to have_http_status(:ok)
        expect(card.reload).to be_active
      end
    end
  end

  describe "activating" do
    it "doesn't unfreeze a card that was already activated" do
      freeze_card(by: manager)
      sign_in(cardholder)

      post :activate, params: { id: card.public_id, last4: card.last4, format: :json }

      expect(response).to have_http_status(:unprocessable_content)
      expect(response.parsed_body).to eq("error" => "Card is already activated.")
      expect(card.reload).to be_frozen
      expect(StripeService::Issuing::Card).not_to have_received(:update)
    end

    it "activates a new card via the dedicated route" do
      card.update!(stripe_status: "inactive", initially_activated: false)
      sign_in(cardholder)

      post :activate, params: { id: card.public_id, last4: card.last4, format: :json }

      expect(response).to have_http_status(:ok)
      expect(card.reload).to be_active.and be_initially_activated
    end

    it "activates a new card via the deprecated route" do
      card.update!(stripe_status: "inactive", initially_activated: false)
      sign_in(cardholder)

      patch :update, params: { id: card.public_id, status: "active", last4: card.last4, format: :json }

      expect(response).to have_http_status(:ok)
      expect(card.reload).to be_active.and be_initially_activated
    end

    it "refuses in a financially frozen organization via the deprecated route" do
      card.update!(stripe_status: "inactive", initially_activated: false)
      event.update!(financially_frozen: true)
      sign_in(cardholder)

      patch :update, params: { id: card.public_id, status: "active", last4: card.last4, format: :json }

      expect(response).to have_http_status(:forbidden)
      expect(card.reload).not_to be_initially_activated
    end
  end
end
