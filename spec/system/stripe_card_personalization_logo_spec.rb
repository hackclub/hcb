# frozen_string_literal: true

require "rails_helper"

# Stripe only accepts card logos drawn in black on an opaque white background.
# The logo is blended into the card so that background disappears; drawing its
# silhouette instead painted the whole image as a solid block.
RSpec.describe "Stripe card personalization logos", type: :system do
  let_it_be(:user) { create(:user, phone_number: "+18556254225", phone_number_verified: true) }
  let_it_be(:event) { create(:event) }
  let(:black_design) { create_design("black") }
  let(:white_design) { create_design("white") }

  def create_design(color)
    design = StripeCard::PersonalizationDesign.create!(event:, color:, stripe_name: "#{color.titleize} design", stripe_status: "active")
    design.logo.attach(io: Rails.root.join("spec/fixtures/files/receipt.png").open, filename: "logo.png", content_type: "image/png")
    design
  end

  def create_physical_card(design, **attributes)
    create(
      :stripe_card,
      :with_stripe_id,
      event:,
      stripe_cardholder: create(:stripe_cardholder, user:),
      personalization_design: design,
      card_type: "physical",
      initially_activated: true,
      stripe_shipping_name: user.full_name,
      stripe_shipping_address_line1: "15 Falls Rd",
      stripe_shipping_address_city: "Shelburne",
      stripe_shipping_address_state: "VT",
      stripe_shipping_address_postal_code: "05482",
      stripe_shipping_address_country: "US",
      **attributes,
    )
  end

  def blend_modes(selector)
    all(selector, visible: :all, minimum: 1).map { |image| image.evaluate_script("getComputedStyle(this).mixBlendMode") }
  end

  before_all do
    create(:organizer_position_invite, :accepted, event:, user:)
  end

  def visit_cards_overview
    sign_in(user)
    visit event_cards_overview_path(event)
    click_on "No thanks, bring me straight to HCB"
    # The overlay fades out over a second and intercepts clicks until it is gone
    expect(page).to have_no_css(".welcome")
  end

  describe "on a card" do
    it "screens the logo onto a black card" do
      create_physical_card(black_design)
      visit_cards_overview

      expect(blend_modes(".stripe-card.stripe-card--black .stripe-card__personalization-image")).to eq(["screen"])
    end

    it "multiplies the logo onto a white card" do
      create_physical_card(white_design)
      visit_cards_overview

      expect(blend_modes(".stripe-card.stripe-card--white .stripe-card__personalization-image")).to eq(["multiply"])
    end

    it "blends the logo on both halves of a canceled card" do
      create_physical_card(black_design, stripe_status: "canceled")
      visit_cards_overview

      expect(page).to have_css(".canceled-card-wrapper")
      expect(blend_modes(".stripe-card.stripe-card--black .stripe-card__personalization-image")).to eq(%w[screen screen])
    end
  end

  describe "in the order card design picker" do
    it "blends each design's logo into its card color" do
      black_design
      white_design
      visit_cards_overview

      click_on "Order a card", match: :first
      within("#order_card") { find("label", text: "Plastic").click }

      within("#order_card") do
        expect(page).to have_text("Card design")
        expect(blend_modes(".stripe-card--black .stripe-card__personalization-image")).to eq(["screen"])
        expect(blend_modes(".stripe-card--white .stripe-card__personalization-image")).to eq(["multiply"])
      end
    end
  end
end
