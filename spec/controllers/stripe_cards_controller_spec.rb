# frozen_string_literal: true

require "rails_helper"

RSpec.describe StripeCardsController do
  include SessionSupport
  render_views

  def setup_context
    user = create(:user, phone_number: "+18556254225")
    event = create(:event)
    create(:organizer_position, user:, event:)
    card = create(
      :stripe_card,
      :with_stripe_id,
      event:,
      stripe_cardholder: create(:stripe_cardholder, user:),
      initially_activated: true,
      card_type: "virtual",
    )

    { user:, event:, card: }
  end

  def details_snapshot(response)
    response
      .parsed_body
      .css("article.card section.details > *")
      .map { |el| el.text.squish }
  end

  describe "#show" do
    it "renders a stripe card" do
      setup_context => { card:, user: }
      create_session(user, verified: true)

      get(:show, params: { id: card.id })

      expect(response).to have_http_status(:ok)

      expect(details_snapshot(response)).to eq(
        [
          "Activation status Active",
          "Card number •••• •••• •••• 9876",
          "Expiration date 02/2030",
          "CVC •••",
          "Address 8605 Santa Monica Blvd #86294",
          "City West Hollywood",
          "State CA",
          "ZIP/Postal code 90069",
          "Phone number (855) 625-4225",
          "Type Virtual",
          "Network Visa"
        ]
      )
    end

    it "hides the address and phone number from other organizers" do
      setup_context => { card:, event: }
      other_organizer = create(:user)
      create(:organizer_position, user: other_organizer, event:)
      create_session(other_organizer, verified: true)

      get(:show, params: { id: card.id })

      expect(response).to have_http_status(:ok)

      expect(details_snapshot(response)).to eq(
        [
          "Activation status Active",
          "Card number •••• •••• •••• 9876",
          "Expiration date 02/2030",
          "CVC •••",
          "Type Virtual",
          "Network Visa"
        ]
      )
    end

    it "shows the address and phone number to auditors" do
      setup_context => { card: }
      auditor = create(:user, :make_auditor)
      create_session(auditor, verified: true)

      get(:show, params: { id: card.id })

      expect(response).to have_http_status(:ok)

      expect(details_snapshot(response)).to include(
        "Address 8605 Santa Monica Blvd #86294",
        "City West Hollywood",
        "State CA",
        "ZIP/Postal code 90069",
        "Phone number (855) 625-4225"
      )
    end

    context "when a physical card is still shipping" do
      def setup_shipping_context
        setup_context => { user:, event: }
        design = StripeCard::PersonalizationDesign.create!(event:, color: "black", stripe_name: "Test design", stripe_status: "active")
        design.logo.attach(io: Rails.root.join("spec/fixtures/files/receipt.png").open, filename: "logo.png", content_type: "image/png")
        card = create(
          :stripe_card,
          :with_stripe_id,
          event:,
          stripe_cardholder: create(:stripe_cardholder, user:),
          personalization_design: design,
          initially_activated: false,
          card_type: "physical",
          stripe_shipping_name: user.full_name,
          stripe_shipping_address_line1: "15 Falls Rd",
          stripe_shipping_address_city: "Shelburne",
          stripe_shipping_address_state: "VT",
          stripe_shipping_address_postal_code: "05482",
          stripe_shipping_address_country: "US",
        )

        { user:, event:, card: }
      end

      before do
        allow(Geocoder).to receive(:search).and_return([])
        allow(Stripe::Issuing::Card).to receive(:retrieve).and_return(Stripe::Issuing::Card.construct_from({ shipping: nil }))
      end

      it "hides the shipping address from other organizers" do
        setup_shipping_context => { card:, event: }
        other_organizer = create(:user)
        create(:organizer_position, user: other_organizer, event:)
        create_session(other_organizer, verified: true)

        get(:show, params: { id: card.id })

        expect(response).to have_http_status(:ok)
        expect(response.body).not_to include("is on the way!")
        expect(response.body).not_to include("15 Falls Rd")
      end

      it "doesn't link a shipping card to a private organization the cardholder has since left", :aggregate_failures do
        setup_shipping_context => { user:, event: }
        event.update_column(:is_public, false)
        allow(Stripe::Issuing::Card).to receive(:retrieve).and_return(Stripe::Issuing::Card.construct_from({ shipping: { status: "pending", eta: 3.days.from_now.to_i, tracking_number: nil } }))
        OrganizerPosition.find_by!(user:, event:).destroy!
        create_session(user, verified: true)

        get(:shipping)

        expect(response.body).to include("is on the way!", ERB::Util.html_escape(event.name))
        expect(Nokogiri::HTML5(response.body).css("a[href='#{event_path(event)}']")).to be_empty
      end

      it "shows the shipping address to the cardholder and auditors" do
        setup_shipping_context => { card:, user: }

        [user, create(:user, :make_auditor)].each do |viewer|
          create_session(viewer, verified: true)

          get(:show, params: { id: card.id })

          expect(response).to have_http_status(:ok)
          expect(response.body).to include("is on the way!")
          expect(response.body).to include("15 Falls Rd")
        end
      end
    end

    it "requires sudo mode to view the details" do
      setup_context => { card:, user: }
      Flipper.enable(:sudo_mode_2015_07_21, user)

      user_session = create_session(user, verified: true)

      travel(3.hours)

      get(:show, params: { id: card.id, show_details: true })

      expect(response).to have_http_status(:unauthorized)
      expect(response.body).to include("Confirm Access")

      # Simulate a reauthentication (this would happen in
      # `LoginsController#reauthenticate` and result in a redirect back to this
      # page)
      login = create(
        :login,
        user:,
        authenticated_with_email: true,
        is_reauthentication: true
      )
      login.update!(user_session:)

      expect(Stripe::Issuing::Card).to(
        receive(:retrieve)
          .with(id: card.stripe_id, expand: ["cvc", "number"])
          .and_return(
            Stripe::Card.construct_from(
              {
                id: card.stripe_id,
                cvc: "123",
                number: "4242424242424242"
              }
            )
          )
      )

      get(:show, params: { id: card.id, show_details: true })

      expect(response).to have_http_status(:ok)

      expect(details_snapshot(response)).to eq(
        [
          "Activation status Active",
          "Card number 4242 4242 4242 4242",
          "Expiration date 02/2030",
          "CVC 123",
          "Address 8605 Santa Monica Blvd #86294",
          "City West Hollywood",
          "State CA",
          "ZIP/Postal code 90069",
          "Phone number (855) 625-4225",
          "Type Virtual",
          "Network Visa"
        ]
      )
    end
  end

  describe "#freeze" do
    it "does not let a cardholder take over a system freeze" do
      setup_context => { card:, user: }
      allow(User).to receive(:system_user).and_return(create(:user, email: User::SYSTEM_USER_EMAIL))
      card.update!(stripe_status: "inactive", last_frozen_by: User.system_user)
      create_session(user, verified: true)
      expect(StripeService::Issuing::Card).not_to receive(:update)

      post(:freeze, params: { id: card.id })

      expect(flash[:error]).to eq("Card is already frozen")
      expect(card.reload.last_frozen_by).to eq(User.system_user)
    end
  end

  describe "#event_search" do
    let(:user) { create(:user) }
    let!(:zebra) { create(:event, name: "Zebra Club") }
    let!(:aardvark) { create(:event, name: "Aardvark Society") }

    before do
      create(:organizer_position, user:, event: zebra, sort_index: 0)
      create(:organizer_position, user:, event: aardvark, sort_index: 1)
      create_session(user, verified: true)
    end

    def labels = response.parsed_body.pluck("label")

    it "lists the user's organizations in their order" do
      get :event_search, format: :json

      expect(labels).to eq(["Zebra Club", "Aardvark Society"])
    end

    it "filters by name" do
      get :event_search, params: { q: "aard" }, format: :json

      expect(labels).to eq(["Aardvark Society"])
    end

    it "leaves out organizations the user can only read, demo organizations and others' organizations" do
      create(:organizer_position, user:, event: create(:event, name: "Read Only"), role: :reader)
      create(:organizer_position, user:, event: create(:event, name: "Demo", demo_mode: true))
      create(:event, name: "Someone Else's")

      get :event_search, format: :json

      expect(labels).to eq(["Zebra Club", "Aardvark Society"])
    end
  end

  describe "card activities" do
    around do |example|
      PublicActivity.with_tracking { example.run }
    end

    before do
      allow(StripeService::Issuing::Card).to receive(:update)
    end

    def stub_stripe_status(status)
      allow_any_instance_of(StripeCard).to receive(:sync_from_stripe!) do |card|
        card.stripe_status = status
        card
      end
    end

    def card_activity(card)
      PublicActivity::Activity.where(trackable: card).sole
    end

    it "credits the manager who cancelled someone's card" do
      setup_context => { card:, event:, user: cardholder }
      manager = create(:user)
      create(:organizer_position, user: manager, event:, role: :manager)
      create_session(manager, verified: true)
      stub_stripe_status("canceled")

      post(:cancel, params: { id: card.id })

      expect(card_activity(card)).to have_attributes(key: "stripe_card.cancelled", owner: manager, recipient: cardholder, event_id: event.id)
    end

    it "credits the cardholder who unfroze their card" do
      setup_context => { card:, event:, user: cardholder }
      card.update!(stripe_status: "inactive", last_frozen_by: cardholder)
      create_session(cardholder, verified: true)
      stub_stripe_status("active")

      post(:defrost, params: { id: card.id })

      expect(card_activity(card)).to have_attributes(key: "stripe_card.defrosted", owner: cardholder, recipient: cardholder, event_id: event.id)
    end
  end
end
