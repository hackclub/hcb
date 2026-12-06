# frozen_string_literal: true

require "rails_helper"

RSpec.describe StripeCardService::Replace do
  let!(:card) { create(:stripe_card, :with_stripe_id, card_type: "virtual", initially_activated: true) }
  # Each card's status on Stripe, by its Stripe ID
  let(:stripe_statuses) { {} }
  let(:created_cards) { [] }

  before do
    allow(StripeService::Issuing::Card).to receive(:update) do |stripe_id, params|
      stripe_statuses[stripe_id] = params[:status].to_s
    end
    allow(StripeService::Issuing::Card).to receive(:create) do |attrs|
      created_cards << attrs
      stripe_id = "ic_replacement_#{created_cards.size}"
      stripe_statuses[stripe_id] = attrs[:status]
      Stripe::Issuing::Card.construct_from(id: stripe_id)
    end
    allow(StripeService::Issuing::Card).to receive(:retrieve) do |id:|
      Stripe::Issuing::Card.construct_from(id:, spending_controls: { spending_limits: [{ amount: 50_00, interval: "daily", categories: nil }] })
    end
    allow_any_instance_of(StripeCard).to receive(:sync_from_stripe!) do |stripe_card|
      stripe_card.stripe_status = stripe_statuses.fetch(stripe_card.stripe_id, stripe_card.stripe_status)
      stripe_card.initially_activated = true if stripe_card.stripe_status == "active"
      stripe_card.stripe_brand ||= "Visa"
      stripe_card.stripe_exp_month ||= 12
      stripe_card.stripe_exp_year ||= Date.current.year + 3
      stripe_card.last4 ||= "4242"
      stripe_card
    end
  end

  def replace(stripe_card, reason)
    described_class.new(stripe_card:, reason:, ip_address: "127.0.0.1").run
  end

  it "doesn't cancel a lost or stolen card when its replacement can't be ordered" do
    allow_any_instance_of(StripeCard).to receive(:within_card_limit) { |c| c.errors.add(:base, "rate-limited") }

    expect { replace(card, "stolen") }.to raise_error(described_class::InvalidReplacementError, /rate-limited/)

    expect(StripeService::Issuing::Card).not_to have_received(:update)
    expect(card.reload).not_to be_canceled
  end

  # As in StripeCards::ReplacementsController#create, which runs this under the
  # card's row lock and keeps what was done on Stripe when ordering fails
  it "doesn't keep a replacement Stripe refused to create, while keeping the canceled card" do
    allow(StripeService::Issuing::Card).to receive(:create).and_raise(Stripe::InvalidRequestError.new("Cardholder requirements not met", nil))

    card.with_lock do
      expect { replace(card, "stolen") }.to raise_error(described_class::OrderFailedError)
    end

    expect(card.reload).to be_canceled
    expect(card.cancellation_reason).to eq("stolen")
    expect(card.replacements).to be_empty
    expect(StripeCard.where(stripe_id: nil)).to be_empty
  end

  it "carries over the card's spending limits and cash withdrawals" do
    card.update!(cash_withdrawal_enabled: true)

    replacement = replace(card, "stolen")

    expect(created_cards.last[:spending_controls]).to eq(spending_limits: [{ amount: 50_00, interval: "daily" }])
    expect(replacement.cash_withdrawal_enabled).to be(true)
  end

  describe "a freeze on the card an unactivated replacement replaces" do
    let(:manager) { create(:user) }
    # Ordered to replace the card and not yet activated, so it shares its number
    let(:pending_replacement) do
      create(:stripe_card, :with_stripe_id, event: card.event, stripe_cardholder: card.stripe_cardholder,
                                            replacement_for: card, replacement_reason: "expired", stripe_status: "inactive")
    end

    before { card.update!(stripe_status: "inactive", last_frozen_by: manager) }

    it "carries over to the card replacing the unactivated one" do
      replacement = replace(pending_replacement, "stolen")

      expect(card.reload).to be_canceled
      expect(pending_replacement.reload).to be_canceled
      expect(replacement.reload).to be_frozen
      expect(replacement.last_frozen_by).to eq(manager)
    end
  end
end
