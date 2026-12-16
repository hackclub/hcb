# frozen_string_literal: true

require "rails_helper"

RSpec.describe "User homepage", type: :request do
  include_context "card locking charges"

  def sign_in_with(user)
    session = create(:user_session, user:, expiration_at: 1.hour.from_now)
    allow_any_instance_of(SessionsHelper).to receive(:find_current_session).and_return(session)
  end

  before do
    allow(YellowPages::Merchant).to receive(:lookup).and_return(double(name: nil))
    create(:organizer_position, user:, event:)
    sign_in_with(user)
  end

  context "without the new homepage" do
    it "lists the user's organizations" do
      get root_path

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("Your organizations")
      expect(response.body).not_to include("Card spending")
    end
  end

  context "with the new homepage" do
    before { Flipper.enable_actor(:user_homepage_2026_12_16, user) }

    it "shows the user's card spending and recent card transactions" do
      create_settled_card_charge(user:, settled_at: 1.hour.ago, amount_cents: -12_34)

      get root_path

      expect(response).to have_http_status(:ok)
      body = Nokogiri::HTML(response.body)
      expect(body.text).to include("Card spending", "Recent card transactions", "$12.34", event.name)
      expect(body.at_css("turbo-frame#spending")["src"]).to eq(my_spending_path)
    end

    it "leaves the spending overview out for someone who hasn't used a card" do
      get root_path

      expect(response).to have_http_status(:ok)
      expect(response.body).not_to include("Card spending")
      expect(response.body).to include(event.name)
    end

    it "renders the spending breakdown for a timeframe" do
      create_settled_card_charge(user:, settled_at: 2.months.ago, amount_cents: -40_00)

      get my_spending_path(timeframe: "Past year")

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("By organization and grant", "$40.00")

      get my_spending_path

      expect(response.body).to include("No card spending in this timeframe")
    end

    it "links to the organizations and grants pages from the nav" do
      get root_path

      expect(response.body).to include(my_organizations_path)
    end
  end

  describe "the pages the new homepage links to" do
    it "lists every organization" do
      get my_organizations_path

      expect(response).to have_http_status(:ok)
      expect(response.body).to include(event.name)
    end

    it "lists every card transaction" do
      create_settled_card_charge(user:, settled_at: 1.day.ago, amount_cents: -7_00)

      get my_transactions_path

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("$7.00")
    end

    it "lists grants" do
      allow_any_instance_of(CardGrant).to receive(:transfer_money)
      create(:card_grant, event:, user:, stripe_card: nil, purpose: "Snacks")

      get my_grants_path

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("Snacks")
    end
  end
end
